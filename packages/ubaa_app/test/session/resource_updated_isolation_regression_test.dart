import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' hide SpocSubmitAction;
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('评教写入完成与核对事件共同触发一次只读刷新', () async {
    final pause = AsyncPause();
    final client = FakeBridgeSessionClient()
      ..corePauseFor = ((id) => id == CoreSlotId.evaluation ? pause : null);
    client.onWrite = (operation) async {
      client.emitEvent(
        const ResourceNeedsRefreshEvent('evaluation', mutationSeq: 7),
      );
      return ActionResult(operation: operation, success: true, message: '已提交');
    };
    final session = AppSession(
      configDir: '/tmp/ubaa-evaluation-reconcile',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    session.store.evaluation.seed(
      const ReadResult<EvaluationCoursesResponse>(
        data: EvaluationCoursesResponse(
          failedScopes: <String>[],
          courses: <EvaluationCourse>[
            EvaluationCourse(
              id: 'old',
              kcmc: '旧课程',
              bpmc: '教师',
              isEvaluated: false,
              submitEligibility: ActionEligibility.unknown,
            ),
          ],
          progress: EvaluationProgress(
            totalCourses: 1,
            evaluatedCourses: 0,
            pendingCourses: 1,
          ),
        ),
      ),
      updatedAt: DateTime.now(),
    );
    final result = await session.current.evaluationSubmitCourses(const [
      EvaluationSubmitTarget(rwid: 'r', wjid: 'w', kcdm: 'k'),
    ]);
    expect(result.success, isTrue);
    await pause.reached;
    expect(session.store.evaluation.value.hasData, isFalse);
    expect(session.store.lastSeenMutationSeq, 7);
    expect(
      client.fetchedCoreSlots.where((id) => id == CoreSlotId.evaluation),
      hasLength(1),
    );
    expect(client.writeOperations, [WriteOperation.evaluationSubmitCourses]);
    pause.release();
    await Future<void>.delayed(Duration.zero);
    expect(session.store.evaluation.value.data?.data.courses, isEmpty);
  });

  test('写后失效失败先撤下旧课程操作，再只读核对一次', () async {
    final pause = AsyncPause();
    final client = FakeBridgeSessionClient()
      ..corePauseFor = ((id) => id == CoreSlotId.evaluation ? pause : null);
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final session = AppSession(
      configDir: '/tmp/ubaa-reconcile',
      bridge: adapter,
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    session.store.evaluation.seed(
      const ReadResult<EvaluationCoursesResponse>(
        data: EvaluationCoursesResponse(
          failedScopes: <String>[],
          courses: <EvaluationCourse>[
            EvaluationCourse(
              id: 'old',
              kcmc: '旧课程',
              bpmc: '教师',
              isEvaluated: false,
              submitEligibility: ActionEligibility.unknown,
            ),
          ],
          progress: EvaluationProgress(
            totalCourses: 1,
            evaluatedCourses: 0,
            pendingCourses: 1,
          ),
        ),
      ),
      updatedAt: DateTime.now(),
    );
    client.emitEvent(const ResourceNeedsRefreshEvent('evaluation'));
    await pause.reached;
    expect(session.store.evaluation.value.hasData, isFalse);
    expect(
      client.fetchedCoreSlots.where((id) => id == CoreSlotId.evaluation),
      hasLength(1),
    );
    expect(client.writeOperations, isEmpty);
    pause.release();
    await Future<void>.delayed(Duration.zero);
    expect(session.store.evaluation.value.data?.data.courses, isEmpty);
  });

  test(
    'AsyncPause 并发交错：换号期间旧账号迟到的 ResourceUpdated 本地重读不得泄漏到新账号 ResourceStore',
    () async {
      final localReadPause = AsyncPause();
      final innerA = FakeBridgeSessionClient(accountId: 'user-a')
        ..localCoreData[CoreSlotId.spocAssignments] =
            const ReadResult<SpocAssignments>(
              data: SpocAssignments(
                termCode: '2026-2027-1',
                assignments: <SpocAssignmentSummary>[
                  SpocAssignmentSummary(
                    assignmentId: 'a-secret',
                    courseId: 'c-secret',
                    courseName: '账号A私密课程',
                    title: '账号A私密SPOC作业',
                    submissionStatus: SpocSubmissionStatus.unsubmitted,
                    submissionStatusText: '未提交',
                  ),
                ],
              ),
            );
      final clientA = _PausedLocalClient(
        innerA,
        localReadPause: localReadPause,
      );
      final clientB = FakeBridgeSessionClient(accountId: 'user-b');
      final adapter = _SwitchingAdapter(
        clientA: clientA,
        clientB: clientB,
        bootstrapByAccount: <String, BootstrapData>{
          'user-a': sampleBootstrapData(accountId: 'user-a'),
          'user-b': sampleBootstrapData(accountId: 'user-b'),
        },
      );
      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id-a', username: 'user-a'),
      );
      final session = AppSession(
        configDir: '/tmp/ubaa-local-read-leak',
        bridge: adapter,
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);

      await session.bootstrap(triggerStartupRevalidation: false);
      innerA.emitEvent(
        const ResourceUpdatedEvent(
          resource: 'spoc',
          mutationSeq: 9,
          batchFinal: true,
        ),
      );
      await localReadPause.reached;

      await session.logout(clearAccount: true);
      await session.login(
        const LoginInput(username: 'user-b', password: 'pw-b'),
        triggerStartupRevalidation: false,
      );
      expect(session.user.value?.username, 'user-b');
      expect(session.store.spocAssignments.value.data, isNull);

      localReadPause.release();
      await Future<void>.delayed(Duration.zero);

      expect(session.store.spocAssignments.value.data, isNull);
    },
  );
}

final class _SwitchingAdapter implements BridgeAdapter {
  _SwitchingAdapter({
    required this.clientA,
    required this.clientB,
    required this.bootstrapByAccount,
  });

  final BridgeSessionClient clientA;
  final BridgeSessionClient clientB;
  final Map<String, BootstrapData> bootstrapByAccount;

  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async => clientB;

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    BridgeAppService? appService,
    required String accountId,
    required String expectedIdentity,
    ({String directory, int generation})? authority,
    required List<int> cacheKey,
  }) {
    final client = expectedIdentity == 'user-a' ? clientA : clientB;
    return (client: client, snapshot: bootstrapByAccount[expectedIdentity]!);
  }
}

final class _PausedLocalClient implements BridgeSessionClient {
  _PausedLocalClient(this.inner, {this.localReadPause});

  final FakeBridgeSessionClient inner;
  final AsyncPause? localReadPause;

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) async {
    if (localReadPause != null && id == CoreSlotId.spocAssignments) {
      await localReadPause!.pause();
    }
    return inner.readLocalCoreSlot(id, scopeKey: scopeKey);
  }

  @override
  Stream<AppBridgeEvent> subscribeEvents() => inner.subscribeEvents();
  @override
  void supplyL0bCredential(String requestId, String password) =>
      inner.supplyL0bCredential(requestId, password);
  @override
  void declineL0bCredential(String requestId) =>
      inner.declineL0bCredential(requestId);
  @override
  void declineL0bCredentialTransient(String requestId) =>
      inner.declineL0bCredentialTransient(requestId);
  @override
  Future<BykcCourseImage> bykcCourseImage(String src) =>
      inner.bykcCourseImage(src);
  @override
  void prepareManualRetry() => inner.prepareManualRetry();
  @override
  Future<BridgeLoginOutcome> login(String username, String password) =>
      inner.login(username, password);
  @override
  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) => inner.activateAccount(
    accountId: accountId,
    expectedIdentity: expectedIdentity,
    cacheKey: cacheKey,
  );
  @override
  Future<void> logout() => inner.logout();
  @override
  Future<void> dispose() => inner.dispose();
  @override
  void onNetworkChanged({required bool online}) =>
      inner.onNetworkChanged(online: online);
  @override
  void onForegroundResumed({
    required Duration backgroundDuration,
    required bool networkChanged,
  }) => inner.onForegroundResumed(
    backgroundDuration: backgroundDuration,
    networkChanged: networkChanged,
  );
  @override
  Future<void> resetNetworkRouting() => inner.resetNetworkRouting();
  @override
  void bindAccountGeneration({
    required int generation,
    required bool retainSession,
    String? expectedUsername,
    String? authorityDirectory,
  }) => inner.bindAccountGeneration(
    generation: generation,
    retainSession: retainSession,
    expectedUsername: expectedUsername,
    authorityDirectory: authorityDirectory,
  );
  @override
  void revokeAccountGeneration() => inner.revokeAccountGeneration();
  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) =>
      inner.bindIbuaaTicketKey(accountId: accountId, key: key);
  @override
  Future<void> reauthenticateIbuaa(String username, String password) =>
      inner.reauthenticateIbuaa(username, password);
  @override
  Future<String> exportRawDiagnostics() => inner.exportRawDiagnostics();
  @override
  bool rawDiagnosticsEnabled() => inner.rawDiagnosticsEnabled();
  @override
  void setRawDiagnosticsEnabled(bool enabled) =>
      inner.setRawDiagnosticsEnabled(enabled);
  @override
  Future<AccountScope> accountScope() => inner.accountScope();
  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) =>
      inner.setCampusPreference(preference);
  @override
  ClassroomService? get classroom => inner.classroom;
  @override
  SpocFilesService? get spocFiles => inner.spocFiles;
  @override
  IhomeService? get ihome => inner.ihome;
  @override
  MailService? get mail => inner.mail;
  @override
  RepairService? get repair => inner.repair;
  @override
  BhpanService? get bhpan => inner.bhpan;
  @override
  CloudPrintService? get cloudPrint => inner.cloudPrint;
  @override
  AgendaBackend? get agendaBackend => inner.agendaBackend;
  @override
  Future<BridgeCacheUsage> cacheUsage() => inner.cacheUsage();
  @override
  Future<CacheClearOutcome> clearBusinessCache() => inner.clearBusinessCache();
  @override
  Future<List<String>> readJudgeOverrides({required String term}) =>
      inner.readJudgeOverrides(term: term);
  @override
  Future<GradeScoreBaseline?> readGradeScoreBaseline({
    required String term,
    StudentKind? degree,
  }) => inner.readGradeScoreBaseline(term: term, degree: degree);
  @override
  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    StudentKind? degree,
  }) => inner.updateGradeScoreBaseline(latest: latest, degree: degree);
  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      inner.readCachedCampusAccount();
  @override
  Future<ReadResult<FinanceIncomes>?> readCachedFinance() =>
      inner.readCachedFinance();
  @override
  Future<ReadResult<FinanceIncomes>> fetchFinanceIncomes() =>
      inner.fetchFinanceIncomes();
  @override
  Future<ReadResult<FinancePrivateReimbursements>?>
  readCachedFinancePrivateReimbursements() =>
      inner.readCachedFinancePrivateReimbursements();
  @override
  Future<ReadResult<FinancePrivateReimbursements>>
  fetchFinancePrivateReimbursements() =>
      inner.fetchFinancePrivateReimbursements();
  @override
  Future<ReadResult<HealthCloudPage>> fetchHealthCloudPage({String? year}) =>
      inner.fetchHealthCloudPage(year: year);
  @override
  Future<ReadResult<DormitorySnapshot>> fetchDormitorySnapshot() =>
      inner.fetchDormitorySnapshot();
  @override
  Future<HomeTodoProjection?> projectHomeTodos({
    required HomeTodoRequest request,
  }) => inner.projectHomeTodos(request: request);
  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => inner.fetchCoreSlot(
    id,
    scopeKey: scopeKey,
    forceRefresh: forceRefresh,
    cancellation: cancellation,
  );
  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) =>
      inner.readLocalDynamicSlot(key);

  @override
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => inner.fetchDynamicSlot(
    key,
    forceRefresh: forceRefresh,
    cancellation: cancellation,
  );
  @override
  Future<ActionResult> bykcSelectCourse(int courseId) =>
      inner.bykcSelectCourse(courseId);
  @override
  Future<ActionResult> bykcDeselectCourse(int courseId) =>
      inner.bykcDeselectCourse(courseId);
  @override
  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) =>
      inner.bykcSignCourse(courseId: courseId, kind: kind, lat: lat, lng: lng);
  @override
  ScannedSigninQr parseSigninScanQr(String raw) => inner.parseSigninScanQr(raw);
  @override
  Future<SigninScanHandle> prepareSigninScan() => inner.prepareSigninScan();
  @override
  Future<ActionResult> libbookReserve(LibbookReserveAction action) =>
      inner.libbookReserve(action);
  @override
  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) =>
      inner.libbookCancelBooking(action);
  @override
  Future<ActionResult> libraryLoanRenew(
    LibraryLoanRenewRequest request, {
    ConnectionMode? expectedRoute,
  }) => inner.libraryLoanRenew(request, expectedRoute: expectedRoute);
  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) =>
      inner.ygdkSubmit(input);
  @override
  Future<ActionResult> cgyySubmitReservation(
    CgyySubmitInput input, {
    ConnectionMode? expectedRoute,
  }) => inner.cgyySubmitReservation(input, expectedRoute: expectedRoute);
  @override
  Future<ActionResult> cgyyCancelOrder(int orderId) =>
      inner.cgyyCancelOrder(orderId);
  @override
  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha() =>
      inner.hangzhouCgyyCaptcha();
  @override
  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) => inner.hangzhouCgyySubmitReservation(input);
  @override
  Future<ActionResult> hangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  }) => inner.hangzhouCgyyCancelOrder(orderId: orderId, reason: reason);
  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) => inner.evaluationSubmitCourses(targets);
  @override
  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) => inner.spocSubmitAssignment(action: action, path: path, name: name);
  @override
  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
    required ConnectionMode expectedRoute,
  }) => inner.ihomeSetReaction(
    id: id,
    reaction: reaction,
    enabled: enabled,
    expectedRoute: expectedRoute,
  );
  @override
  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  }) => inner.cloudPrintUpload(files: files, options: options);
  @override
  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  }) => inner.cloudPrintDelete(scans: scans, ids: ids);
  @override
  Future<ActionResult> bhpanWrite(BhpanMutation request) =>
      inner.bhpanWrite(request);
  @override
  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
  }) => inner.bhpanUpload(parent: parent, path: path, name: name);
  @override
  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  }) => inner.setCourseHubLink(term: term, courseId: courseId, linked: linked);
  @override
  Future<String> signinQr(String courseId, {int offsetMs = 0}) =>
      inner.signinQr(courseId, offsetMs: offsetMs);
  @override
  Future<ReadResult<CgyyPurposeTypes>> cgyyPurposeTypes({
    bool forceRefresh = false,
  }) => inner.cgyyPurposeTypes(forceRefresh: forceRefresh);
  @override
  Future<CgyyLockDisplaySession> openCgyyLockDisplay() =>
      inner.openCgyyLockDisplay();
  @override
  UndergraduateGradeStatistics combineUndergraduateStatistics(
    List<UndergraduateGradeStatistics> terms,
  ) => inner.combineUndergraduateStatistics(terms);
  @override
  GradeStatistics combineGraduateStatistics(List<GradeStatistics> terms) =>
      inner.combineGraduateStatistics(terms);
}
