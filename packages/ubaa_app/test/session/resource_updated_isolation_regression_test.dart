import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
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
      const FeatureResult.success(summary: '旧课程'),
      updatedAt: DateTime.now(),
    );
    final result = await session.evaluationSubmitCourses(const [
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
    expect(session.store.evaluation.value.data?.isEmpty, isTrue);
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
      const FeatureResult.success(summary: '旧课程'),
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
    expect(session.store.evaluation.value.data?.isEmpty, isTrue);
  });

  test(
    'AsyncPause 并发交错：换号期间旧账号迟到的 ResourceUpdated 本地重读不得泄漏到新账号 ResourceStore',
    () async {
      final localReadPause = AsyncPause();
      final innerA = FakeBridgeSessionClient(accountId: 'user-a')
        ..localCoreData[CoreSlotId.spocAssignments] =
            const FeatureResult.success(
              summary: '账号A作业',
              details: <FeatureDetail>[FeatureDetail(title: '账号A私密SPOC作业')],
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

  test('AsyncPause 并发交错：换号期间旧账号迟到的 checkMutationSeq 不得污染新账号水位', () async {
    final seqPause = AsyncPause();
    final innerA = FakeBridgeSessionClient(accountId: 'user-a')
      ..mutationSeq = 99;
    final clientA = _PausedLocalClient(innerA, mutationSeqPause: seqPause);
    final clientB = FakeBridgeSessionClient(accountId: 'user-b')
      ..mutationSeq = 1;
    final adapter = _SwitchingAdapter(
      clientA: clientA,
      clientB: clientB,
      bootstrapByAccount: <String, BootstrapData>{
        'user-a': sampleBootstrapData(accountId: 'user-a', mutationSeq: 50),
        'user-b': sampleBootstrapData(accountId: 'user-b', mutationSeq: 1),
      },
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-a', username: 'user-a'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-seq-leak',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    final resumed = session.onForegroundResumed();
    await seqPause.reached;

    await session.logout(clearAccount: true);
    await session.login(
      const LoginInput(username: 'user-b', password: 'pw-b'),
      triggerStartupRevalidation: false,
    );
    expect(session.store.lastSeenMutationSeq, 1);

    seqPause.release();
    await resumed;

    expect(session.store.lastSeenMutationSeq, 1);
  });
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
    required List<int> cacheKey,
  }) {
    final client = expectedIdentity == 'user-a' ? clientA : clientB;
    return (client: client, snapshot: bootstrapByAccount[expectedIdentity]!);
  }
}

final class _PausedLocalClient implements BridgeSessionClient {
  _PausedLocalClient(this.inner, {this.localReadPause, this.mutationSeqPause});

  final FakeBridgeSessionClient inner;
  final AsyncPause? localReadPause;
  final AsyncPause? mutationSeqPause;

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) async {
    if (localReadPause != null && id == CoreSlotId.spocAssignments) {
      await localReadPause!.pause();
    }
    return inner.readLocalCoreSlot(id, scopeKey: scopeKey);
  }

  @override
  Future<StorageWatermark> checkStorageWatermark() async {
    if (mutationSeqPause != null) {
      await mutationSeqPause!.pause();
    }
    return inner.checkStorageWatermark();
  }

  @override
  int get contractVersion => inner.contractVersion;
  @override
  Stream<AppBridgeEvent> subscribeEvents() => inner.subscribeEvents();
  @override
  void supplyL0bCredential(String requestId, String password) =>
      inner.supplyL0bCredential(requestId, password);
  @override
  void declineL0bCredential(String requestId) =>
      inner.declineL0bCredential(requestId);
  @override
  Future<bool> hasSavedSession() => inner.hasSavedSession();
  @override
  Future<BridgeLoginPreparation> prepareLogin() => inner.prepareLogin();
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
  Future<void> logout({BridgeSharedAccount? sharedScope}) =>
      inner.logout(sharedScope: sharedScope);
  @override
  Future<void> dispose() => inner.dispose();
  @override
  void onNetworkChanged({required bool online}) =>
      inner.onNetworkChanged(online: online);
  @override
  Future<void> resetNetworkRouting() => inner.resetNetworkRouting();
  @override
  Future<void> bindSharedAccount(
    BridgeSharedAccount scope, {
    String? expectedUsername,
  }) => inner.bindSharedAccount(scope, expectedUsername: expectedUsername);
  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) =>
      inner.bindIbuaaTicketKey(accountId: accountId, key: key);
  @override
  Future<void> releaseSharedAccountForLogin() =>
      inner.releaseSharedAccountForLogin();
  @override
  Future<void> releaseRevokedSharedAccountForLogin(BridgeSharedAccount scope) =>
      inner.releaseRevokedSharedAccountForLogin(scope);
  @override
  Future<void> clearIbuaaTicket() => inner.clearIbuaaTicket();

  @override
  Future<void> reauthenticateIbuaa(String username, String password) =>
      inner.reauthenticateIbuaa(username, password);
  @override
  Future<String> exportRawDiagnostics() => inner.exportRawDiagnostics();
  @override
  void endLocalSession() => inner.endLocalSession();
  @override
  void clearBusinessSessionCache() => inner.clearBusinessSessionCache();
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
  BhpanService? get bhpan => inner.bhpan;
  @override
  CloudPrintService? get cloudPrint => inner.cloudPrint;
  @override
  AgendaBackend? get agendaBackend => inner.agendaBackend;
  @override
  Future<CacheUsageSummary> cacheUsage() => inner.cacheUsage();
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
    GradeScoreBaseline? legacy,
    StudentKind? degree,
  }) => inner.updateGradeScoreBaseline(
    latest: latest,
    legacy: legacy,
    degree: degree,
  );
  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      inner.readCachedCampusAccount();
  @override
  Future<PortalIdentity> fetchPortalIdentity() => inner.fetchPortalIdentity();
  @override
  Future<NetworkUsage> fetchNetworkUsage() => inner.fetchNetworkUsage();
  @override
  Future<FinanceSnapshot?> readCachedFinance() => inner.readCachedFinance();
  @override
  Future<FinanceSnapshot> fetchFinanceIncomes() => inner.fetchFinanceIncomes();
  @override
  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) =>
      inner.fetchHealthCloudPage(year: year);
  @override
  Future<DormitorySnapshot> fetchDormitorySnapshot() =>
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
  Future<ActionResult> libraryLoanRenew(LibraryLoanRenewRequest request) =>
      inner.libraryLoanRenew(request);
  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) =>
      inner.ygdkSubmit(input);
  @override
  Future<ActionResult> cgyySubmitReservation(CgyySubmitInput input) =>
      inner.cgyySubmitReservation(input);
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
  }) => inner.ihomeSetReaction(id: id, reaction: reaction, enabled: enabled);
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
  Future<FeatureResult> cgyyPurposeTypes({bool forceRefresh = false}) =>
      inner.cgyyPurposeTypes(forceRefresh: forceRefresh);
  @override
  Future<CgyyLockDisplaySession> openCgyyLockDisplay() =>
      inner.openCgyyLockDisplay();
}
