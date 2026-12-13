import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import 'business_fixture.dart';

class _EvaluationWrites extends HandoffWrites {
  _EvaluationWrites(this.outcome);
  final EvaluationCourseOutcome outcome;

  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) async {
    final target = targets.single;
    sent.add(target.kcdm);
    final success = outcome == EvaluationCourseOutcome.success;
    return ActionResult(
      operation: WriteOperation.evaluationSubmitCourses,
      success: success,
      message: '',
      evaluationResult: EvaluationBatchResult(
        success: success,
        outcomeUnknown: outcome == EvaluationCourseOutcome.outcomeUnknown,
        items: [
          EvaluationCourseResult(
            target: target,
            courseName: target.kcdm,
            outcome: outcome,
            message: '合成回执',
          ),
        ],
      ),
    );
  }
}

void main() {
  for (final (first, accept, phase, status) in [
    (EvaluationCourseOutcome.success, true, AiPhase.applied, '已完成'),
    (EvaluationCourseOutcome.failure, true, AiPhase.failed, '失败'),
    (EvaluationCourseOutcome.success, false, AiPhase.declined, '已拒绝'),
    (EvaluationCourseOutcome.outcomeUnknown, true, AiPhase.unknown, '结果未确认'),
  ]) {
    test('首门$status，第二门拒绝或停止时保留逐门回执与实际办理结果', () async {
      const names = ['高数', '英语'];
      final client = FakeBridgeSessionClient();
      client.remoteCoreData[CoreSlotId.evaluation] = businessPage([
        for (final name in names)
          FeatureDetail(
            title: name,
            subtitle: '合成教师',
            presentation: EvaluationCoursePresentation(
              courseId: name,
              isEvaluated: false,
            ),
            actions: [
              EvaluationSubmitAction(
                eligibility: ActionEligibility.allowed,
                target: EvaluationSubmitTarget(
                  rwid: '任务',
                  wjid: '问卷',
                  kcdm: name,
                ),
              ),
            ],
          ),
      ]);
      final writes = _EvaluationWrites(first);
      final business = AssistantBusiness(
        client,
        writes,
        ihome: () => null,
        report: (_) {},
      );
      final phases = <AiPhase>[];
      var confirmations = 0;
      final result = await business.runVerified(
        BridgeAiBusinessDecision(
          allowChoice: false,
          preferred: [],
          fields: ['batchName', 'batchName'],
          plan: BridgeAiBusinessPlan(
            operation: BridgeAiBusiness.evaluation,
            terms: names,
            exclude: [],
          ),
        ),
        AiBusinessInteraction(
          choose: (_) async => fail('目标已明确'),
          confirm: (_, _) async => ++confirmations == 1 && accept,
        ),
        prompt: '帮我评教高数和英语',
        fullAccess: false,
        current: () async => true,
        onPhase: phases.add,
      );
      final unknown = phase == AiPhase.unknown;
      expect(writes.sent, [if (accept) '高数']);
      expect(confirmations, unknown ? 1 : 2);
      expect(result, contains('高数：$status'));
      expect(result, contains(unknown ? '英语：未执行' : '英语：已拒绝'));
      if (unknown) expect(result, contains('高数当前显示待评'));
      expect(phases.last, phase);
    });
  }
}
