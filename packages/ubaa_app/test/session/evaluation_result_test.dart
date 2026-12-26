import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  const first = EvaluationSubmitTarget(rwid: '任务', wjid: '问卷', kcdm: '高数');
  const second = EvaluationSubmitTarget(rwid: '任务', wjid: '问卷', kcdm: '英语');
  for (final firstOutcome in [
    EvaluationCourseOutcome.failure,
    EvaluationCourseOutcome.outcomeUnknown,
    EvaluationCourseOutcome.success,
  ]) {
    test('评教首门 $firstOutcome 时按逐门结果处理旧资格和核对提示', () async {
      final unknown = firstOutcome == EvaluationCourseOutcome.outcomeUnknown;
      final reconcile = firstOutcome != EvaluationCourseOutcome.failure;
      final client = FakeBridgeSessionClient();
      final pause = AsyncPause();
      client.corePauseFor = (id) => id == CoreSlotId.evaluation ? pause : null;
      client.onWrite = (operation) async {
        if (reconcile) {
          client.emitEvent(
            const ResourceNeedsRefreshEvent('evaluation', mutationSeq: 9),
          );
        }
        return ActionResult(
          operation: operation,
          success: false,
          message: '评教回执',
          evaluationResult: EvaluationBatchResult(
            success: false,
            outcomeUnknown: unknown,
            items: [
              EvaluationCourseResult(
                target: first,
                courseName: '高数',
                outcome: firstOutcome,
                message: '首门回执',
              ),
              EvaluationCourseResult(
                target: second,
                courseName: '英语',
                outcome: unknown
                    ? EvaluationCourseOutcome.unattempted
                    : EvaluationCourseOutcome.failure,
                message: '第二门回执',
              ),
            ],
          ),
        );
      };
      final session = AppSession(
        configDir: '/tmp/ubaa-evaluation-result',
        bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'id',
            username: 'fixture-user',
          ),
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
      final result = await session.current.evaluationSubmitCourses([
        first,
        second,
      ]);
      expect(result.success, isFalse);
      expect(result.issue?.action == UiErrorAction.verify, unknown);
      if (reconcile) {
        await pause.reached;
        expect(session.store.lastSeenMutationSeq, 9);
        expect(session.store.evaluation.value.hasData, isFalse);
        pause.release();
      } else {
        expect(session.store.evaluation.value.stale, isFalse);
        expect(
          session.store.evaluation.value.data?.data.courses.single.kcmc,
          '旧课程',
        );
        expect(
          session.current.featureMutations,
          isNot(contains(FeatureId.evaluation)),
        );
      }
      await Future<void>.delayed(Duration.zero);
      expect(
        client.fetchedCoreSlots.where((id) => id == CoreSlotId.evaluation),
        hasLength(reconcile ? 1 : 0),
      );
      expect(client.writeOperations, [WriteOperation.evaluationSubmitCourses]);
    });
  }
}
