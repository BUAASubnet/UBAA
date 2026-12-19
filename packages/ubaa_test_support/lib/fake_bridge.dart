import 'dart:async';
import 'dart:typed_data';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import 'async_pause.dart';
import 'demo_classroom.dart';

BootstrapData sampleBootstrapData({
  String accountId = 'fixture-user',
  String? displayName = '测试同学',
  int mutationSeq = 1,
  int agendaChangeFingerprint = 0,
  int accountEpoch = 1,
  DateTime? fetchedAt,
  List<FeatureDetail> todayDetails = const <FeatureDetail>[
    FeatureDetail(title: '高等数学', subtitle: '08:00 沙河 J3-201'),
  ],
  List<HomeTodo> homeTodos = const <HomeTodo>[],
}) {
  final ts = fetchedAt ?? DateTime.now();
  final evidence = DataEvidence(
    origin: DataOrigin.persisted,
    fetchedAt: ts,
    complete: true,
    savedForOffline: true,
    accountId: accountId,
    scopeDate: homeDateKey(homeCampusTime(ts)),
  );
  return BootstrapData(
    todaySchedule: todayDetails.isEmpty
        ? FeatureResult.empty(evidence: evidence)
        : FeatureResult.success(
            summary: '${todayDetails.length}门今日课程',
            details: todayDetails,
            evidence: evidence,
          ),
    weekSchedule: FeatureResult.success(
      summary: '${todayDetails.length}门课程',
      details: todayDetails,
      evidence: evidence,
    ),
    homeTodos: homeTodos,
    maskedProfile: UserSummary(username: accountId, displayName: displayName),
    displayProfile: UserSummary(username: accountId, displayName: displayName),
    campusProfile: PortalIdentity(
      identity: '本科生',
      department: '计算机学院',
      fetchedAt: ts,
    ),
    mutationSeq: mutationSeq,
    agendaChangeFingerprint: agendaChangeFingerprint,
    accountEpoch: accountEpoch,
    fetchedAt: ts,
  );
}

final class MemoryLocalAccountStore implements LocalAccountStore {
  MemoryLocalAccountStore({
    LocalAccount? initialAccount,
    bool canRestore = true,
    int generation = 1,
  }) : _account = initialAccount,
       _canRestore = initialAccount != null && canRestore,
       _generation = generation;

  LocalAccount? _account;
  bool _canRestore;
  int _generation;
  Object? readError;
  Object? cacheKeyError;
  final List<String> resetCacheKeyIds = <String>[];
  final List<String> removedAccountIds = <String>[];

  @override
  Future<LocalAccountState?> read() async {
    if (readError != null) throw readError!;
    return LocalAccountState(
      account: _account,
      canRestore: _canRestore,
      generation: _generation,
    );
  }

  @override
  Future<LocalAccountState> retain(
    String username, {
    required bool retainSession,
  }) async {
    final trimmed = username.trim();
    _account = LocalAccount(id: 'id-$trimmed', username: trimmed);
    _canRestore = retainSession;
    _generation++;
    return LocalAccountState(
      account: _account,
      canRestore: _canRestore,
      generation: _generation,
    );
  }

  @override
  Future<Uint8List> cacheKey(LocalAccount account) async {
    if (cacheKeyError != null) throw cacheKeyError!;
    return Uint8List.fromList(List<int>.filled(32, account.username.length));
  }

  @override
  Future<void> signOut() async {
    _canRestore = false;
    _generation++;
  }

  @override
  Future<void> resetAccountCacheKey(String accountId) async =>
      resetCacheKeyIds.add(accountId);

  @override
  Future<void> removeAccount(String accountId) async {
    removedAccountIds.add(accountId);
    if (_account?.id == accountId) {
      _account = null;
      _canRestore = false;
      _generation++;
    }
  }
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
    this.bootstrapByAccount = const <String, BootstrapData>{},
    this.openError,
    this.openAccountError,
  });

  FakeBridgeSessionClient Function()? openClientFactory;
  FakeBridgeSessionClient Function(String accountId, String expectedIdentity)?
  accountClientFactory;
  Map<String, BootstrapData> bootstrapByAccount;
  Object? openError;
  Object? openAccountError;

  final List<FakeBridgeSessionClient> openedPreAuthClients =
      <FakeBridgeSessionClient>[];
  final Map<String, FakeBridgeSessionClient> accountClients =
      <String, FakeBridgeSessionClient>{};

  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async {
    if (openError != null) throw openError!;
    final client = openClientFactory?.call() ?? FakeBridgeSessionClient();
    openedPreAuthClients.add(client);
    return client;
  }

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    BridgeAppService? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) {
    if (openAccountError != null) throw openAccountError!;
    final client =
        accountClientFactory?.call(accountId, expectedIdentity) ??
        FakeBridgeSessionClient(accountId: expectedIdentity);
    accountClients[accountId] = client;
    final snapshot =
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
    this.contractVersion = supportedBridgeContractVersion,
    this.classroom = const DemoClassroomService(),
    this.spocFiles = const DemoClassroomService(),
    AccountScope scope = const AccountScope(
      academic: StudentKind.undergraduate,
      detectedCampus: CampusArea.beijing,
    ),
  }) : _scope = scope;

  final String accountId;
  @override
  final int contractVersion;
  @override
  final ClassroomService classroom;
  @override
  final SpocFilesService spocFiles;

  @override
  IhomeService? get ihome => null;
  @override
  BhpanService? get bhpan => null;
  @override
  CloudPrintService? get cloudPrint => null;
  @override
  AgendaBackend? get agendaBackend => fakeAgendaBackend;

  AgendaBackend? fakeAgendaBackend;

  final StreamController<AppBridgeEvent> _events =
      StreamController<AppBridgeEvent>.broadcast(sync: true);

  bool savedSession = false;
  int mutationSeq = 1;
  int agendaChangeFingerprint = 0;
  final localImportedSchedules = <String, List<CourseHubWeek>>{};
  final remoteImportedSchedules = <String, List<CourseHubWeek>>{};
  final importedScheduleRequests = <String>[];
  int disposeCalls = 0;
  int logoutCalls = 0;
  int resetNetworkRoutingCalls = 0;
  int checkMutationSeqCalls = 0;
  int clearBusinessCacheCalls = 0;

  final List<bool> networkChangedCalls = <bool>[];
  final List<({String requestId, String password})> suppliedL0bCredentials =
      <({String requestId, String password})>[];
  final List<String> declinedL0bRequestIds = <String>[];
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
  Future<ActionResult> Function(WriteOperation op)? onWrite;
  Future<List<HomeTodo>?> Function(HomeTodoRequest request)? onProjectHomeTodos;
  final Map<String, List<String>> judgeOverridesByTerm =
      <String, List<String>>{};
  final Map<String, GradeScoreBaseline> gradeScoreBaselines =
      <String, GradeScoreBaseline>{};
  CacheUsageSummary? fakeCacheUsage;
  CampusAccountSnapshot cachedCampusAccount = const CampusAccountSnapshot();
  FinanceSnapshot? cachedFinance;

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
  Future<bool> hasSavedSession() async => savedSession;

  @override
  Future<BridgeLoginPreparation> prepareLogin() async =>
      const BridgeLoginPreparation(routes: <BridgeRouteLoginResult>[]);

  @override
  Future<BridgeLoginOutcome> login(String username, String password) async {
    await loginPause?.pause();
    if (loginError != null) throw loginError!;
    savedSession = true;
    return loginOutcome ??
        BridgeLoginOutcome(
          readiness: BridgeLoginReadiness.allReady,
          routes: const <BridgeRouteLoginResult>[],
          profile: BridgeUserProfile(username: username, name: '测试同学'),
        );
  }

  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) async {
    await activatePause?.pause();
    final snapshot =
        activateSnapshot ??
        sampleBootstrapData(
          accountId: expectedIdentity,
          mutationSeq: mutationSeq,
          agendaChangeFingerprint: agendaChangeFingerprint,
        );
    _bootstrapHomeTodos = snapshot.homeTodos;
    return snapshot;
  }

  @override
  Future<void> logout({BridgeSharedAccount? sharedScope}) async {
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
  Future<void> resetNetworkRouting() async {
    resetNetworkRoutingCalls++;
  }

  @override
  Future<StorageWatermark> checkStorageWatermark() async {
    checkMutationSeqCalls++;
    return StorageWatermark(
      cacheMutationSeq: mutationSeq,
      agendaChangeFingerprint: agendaChangeFingerprint,
    );
  }

  @override
  Future<void> bindSharedAccount(
    BridgeSharedAccount scope, {
    String? expectedUsername,
  }) async {}

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) async {}

  @override
  Future<void> releaseSharedAccountForLogin() async {}

  @override
  Future<void> releaseRevokedSharedAccountForLogin(
    BridgeSharedAccount scope,
  ) async {}

  @override
  Future<void> clearIbuaaTicket() async {}

  @override
  Future<void> reauthenticateIbuaa(String username, String password) async {}

  @override
  Future<String> exportRawDiagnostics() async => '{}';

  @override
  void endLocalSession() {}

  @override
  void clearBusinessSessionCache() {}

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
    if (id == CoreSlotId.importedSchedule && scopeKey != null) {
      return localImportedSchedules[scopeKey];
    }
    if (localCoreData.containsKey(id)) return localCoreData[id];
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
    if (onFetchCoreSlot != null) {
      return onFetchCoreSlot!(id, forceRefresh, cancellation);
    }
    if (id == CoreSlotId.importedSchedule && scopeKey != null) {
      importedScheduleRequests.add(scopeKey);
      return remoteImportedSchedules[scopeKey];
    }
    if (remoteCoreData.containsKey(id)) return remoteCoreData[id];
    return _defaultCoreValue(id);
  }

  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) async =>
      localDynamicData[key];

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
    return FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
  }

  final List<PortalIdentity> fetchedPortalIdentities = <PortalIdentity>[];
  PortalIdentity? remotePortalIdentity;
  NetworkUsage? remoteNetworkUsage;
  List<SpocCourse>? remoteSpocCourses;
  String? importedScheduleTermOverride;

  Object? _defaultCoreValue(CoreSlotId id) => switch (id) {
    CoreSlotId.campusProfile => UserSummary(username: accountId),
    CoreSlotId.portalIdentity => PortalIdentity(
      identity: '本科生',
      department: '计算机学院',
      fetchedAt: DateTime.utc(2026, 9, 21),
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
      fetchedAt: DateTime.utc(2026, 9, 21),
    ),
    CoreSlotId.scheduleToday => FeatureResult.empty(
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
    CoreSlotId.spocCourses => remoteSpocCourses ?? const <SpocCourse>[],
    CoreSlotId.importedSchedule => const <CourseHubWeek>[],
    CoreSlotId.homeTodos => _bootstrapHomeTodos ?? const <HomeTodo>[],
    _ => const FeatureResult.empty(resolvedRoute: ConnectionMode.direct),
  };

  Future<ActionResult> _runWrite(WriteOperation op) async {
    writeOperations.add(op);
    if (onWrite != null) return onWrite!(op);
    return ActionResult(operation: op, success: true, message: '合成成功');
  }

  @override
  Future<ActionResult> bykcSelectCourse(int courseId) =>
      _runWrite(WriteOperation.bykcSelectCourse);

  @override
  Future<ActionResult> bykcDeselectCourse(int courseId) =>
      _runWrite(WriteOperation.bykcDeselectCourse);

  @override
  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) => _runWrite(WriteOperation.bykcSignCourse);

  @override
  ScannedSigninQr parseSigninScanQr(String raw) =>
      const ScannedSigninQr(courseId: '1', timestamp: '2026-09-21T08:00:00Z');

  @override
  Future<SigninScanHandle> prepareSigninScan() async => FakeSigninScanHandle();

  @override
  Future<ActionResult> libbookReserve(LibbookReserveAction action) =>
      _runWrite(WriteOperation.libbookReserve);

  @override
  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) =>
      _runWrite(WriteOperation.libbookCancelBooking);

  @override
  Future<ActionResult> libraryLoanRenew(LibraryLoanRenewRequest request) =>
      _runWrite(WriteOperation.libraryLoanRenew);

  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) =>
      _runWrite(WriteOperation.ygdkSubmit);

  @override
  Future<ActionResult> cgyySubmitReservation(CgyySubmitInput input) =>
      _runWrite(WriteOperation.cgyySubmitReservation);

  @override
  Future<ActionResult> cgyyCancelOrder(int orderId) =>
      _runWrite(WriteOperation.cgyyCancelOrder);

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
  ) => _runWrite(WriteOperation.hangzhouCgyySubmitReservation);

  @override
  Future<ActionResult> hangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  }) => _runWrite(WriteOperation.hangzhouCgyyCancelOrder);

  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) => _runWrite(WriteOperation.evaluationSubmitCourses);

  @override
  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) => _runWrite(WriteOperation.spocSubmitAssignment);

  @override
  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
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
  Future<CacheUsageSummary> cacheUsage() async =>
      fakeCacheUsage ??
      CacheUsageSummary(
        accountId: accountId,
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
  Future<GradeScoreBaseline?> readGradeScoreBaseline({
    required String term,
    StudentKind? degree,
  }) async => gradeScoreBaselines[term];

  @override
  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    GradeScoreBaseline? legacy,
    StudentKind? degree,
  }) async {
    final prev = gradeScoreBaselines[latest.termCode] ?? legacy;
    gradeScoreBaselines[latest.termCode] = latest;
    return prev;
  }

  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() async =>
      cachedCampusAccount;

  @override
  Future<PortalIdentity> fetchPortalIdentity() async {
    final identity =
        remotePortalIdentity ??
        cachedCampusAccount.identity ??
        PortalIdentity(
          identity: '本科生',
          department: '计算机学院',
          fetchedAt: DateTime.now(),
        );
    fetchedPortalIdentities.add(identity);
    return identity;
  }

  @override
  Future<NetworkUsage> fetchNetworkUsage() async =>
      remoteNetworkUsage ??
      cachedCampusAccount.network ??
      NetworkUsage(products: const [], fetchedAt: DateTime.now());

  @override
  Future<FinanceSnapshot?> readCachedFinance() async => cachedFinance;

  @override
  Future<FinanceSnapshot> fetchFinanceIncomes() async =>
      cachedFinance ??
      FinanceSnapshot(
        entries: const [],
        total: 0,
        route: ConnectionMode.direct,
        fetchedAt: DateTime.now(),
        fromCache: false,
        savedForOffline: true,
      );

  @override
  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) async =>
      HealthCloudPage(
        years: const [],
        selectedYear: year,
        report: null,
        route: ConnectionMode.direct,
      );

  @override
  Future<DormitorySnapshot> fetchDormitorySnapshot() async =>
      const DormitorySnapshot(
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
        route: ConnectionMode.direct,
      );

  @override
  Future<HomeTodoProjection?> projectHomeTodos({
    required HomeTodoRequest request,
  }) async {
    final todos = await onProjectHomeTodos?.call(request);
    return todos == null ? null : HomeTodoProjection(todos);
  }

  @override
  Future<String> signinQr(String courseId, {int offsetMs = 0}) async =>
      'signin:$courseId:$offsetMs';

  @override
  Future<FeatureResult> cgyyPurposeTypes({bool forceRefresh = false}) async =>
      const FeatureResult.success(
        summary: '用途类型',
        details: <FeatureDetail>[
          FeatureDetail(
            title: '学术研讨',
            presentation: CgyyPurposePresentation(
              key: 1,
              name: '学术研讨',
              isStaticFallback: false,
            ),
          ),
        ],
        resolvedRoute: ConnectionMode.direct,
      );

  @override
  Future<CgyyLockDisplaySession> openCgyyLockDisplay() async =>
      _FakeCgyyLockDisplaySession();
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
