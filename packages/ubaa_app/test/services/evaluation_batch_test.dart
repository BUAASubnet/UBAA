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
    final actual = sent.length == 1 ? outcome : EvaluationCourseOutcome.success;
    final success = actual == EvaluationCourseOutcome.success;
    return ActionResult(
      operation: WriteOperation.evaluationSubmitCourses,
      success: success,
      message: '',
      evaluationResult: EvaluationBatchResult(
        success: success,
        outcomeUnknown: actual == EvaluationCourseOutcome.outcomeUnknown,
        items: [
          EvaluationCourseResult(
            target: target,
            courseName: target.kcdm,
            outcome: actual,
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
    (EvaluationCourseOutcome.failure, true, AiPhase.partial, '失败'),
    (EvaluationCourseOutcome.success, false, AiPhase.declined, '已拒绝'),
    (EvaluationCourseOutcome.outcomeUnknown, true, AiPhase.unknown, '结果未确认'),
  ]) {
    test('清单确认一次，首门$status，按实际回执决定后续提交', () async {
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
          confirm: (_, targets) async {
            expect(targets, contains('高数'));
            expect(targets, contains('英语'));
            confirmations++;
            return accept;
          },
        ),
        prompt: '帮我评教高数和英语',
        fullAccess: false,
        current: () async => true,
        onPhase: phases.add,
      );
      final unknown = phase == AiPhase.unknown;
      expect(writes.sent, [if (accept) '高数', if (accept && !unknown) '英语']);
      expect(confirmations, 1);
      if (accept) {
        expect(result, contains('高数：$status'));
        expect(result, contains(unknown ? '英语：未执行' : '英语：已完成'));
        if (unknown) expect(result, contains('高数当前显示待评'));
      } else {
        expect(result, contains('未提交任何评教'));
      }
      expect(phases.last, phase);
    });
  }
}
