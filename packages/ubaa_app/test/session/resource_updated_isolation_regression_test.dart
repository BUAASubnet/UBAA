import 'dart:async';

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
      final clientA = _PausedLocalClient(innerA);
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
      clientA.localReadPause = localReadPause;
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
  @override
  Future<BridgeSessionClient> openEphemeral({
    required String configDir,
    dynamic appService,
  }) => open(configDir: configDir, appService: appService);
  @override
  Future<void> clearAccountData({
    required String configDir,
    required String accountId,
  }) async {}

  @override
  Future<void> revokeNotificationStorage({
    required String configDir,
    required String accountId,
  }) async {}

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
    required List<int> accountKey,
  }) {
    final client = expectedIdentity == 'user-a' ? clientA : clientB;
    return (client: client, snapshot: bootstrapByAccount[expectedIdentity]!);
  }
}

final class _PausedLocalClient extends DelegatingBridgeSessionClient {
  _PausedLocalClient(super.inner);

  AsyncPause? localReadPause;

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) async {
    if (localReadPause != null && id == CoreSlotId.spocAssignments) {
      await localReadPause!.pause();
    }
    return inner.readLocalCoreSlot(id, scopeKey: scopeKey);
  }
}
