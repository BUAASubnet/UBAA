import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import 'business_fixture.dart';

FeatureDetail _course(String name, {String? id}) => FeatureDetail(
  title: name,
  subtitle: id,
  actions: [
    EvaluationSubmitAction(
      eligibility: ActionEligibility.allowed,
      target: EvaluationSubmitTarget(rwid: id ?? name, wjid: '问卷', kcdm: name),
    ),
  ],
);

void main() {
  final client = FakeBridgeSessionClient();
  final writes = HandoffWrites();
  final business = AssistantBusiness(
    client,
    writes,
    ihome: () => null,
    report: (_) {},
  );
  final confirmations = <String>[];
  Future<String> run(
    List<FeatureDetail> rows, {
    FeaturePagination? pagination,
    String prompt = '全部评教',
    List<String> exclude = const [],
    bool approve = true,
  }) {
    client.remoteCoreData[CoreSlotId.evaluation] = FeatureResult.success(
      resolvedRoute: ConnectionMode.direct,
      details: rows,
      pagination: pagination,
    );
    return business.runVerified(
      BridgeAiBusinessDecision(
        allowChoice: true,
        preferred: [],
        fields: ['batchAll'],
        plan: BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.evaluation,
          terms: ['全部'],
          exclude: exclude,
        ),
      ),
      AiBusinessInteraction(
        choose: (_) async => fail('不改选目标'),
        confirm: (_, label) async {
          confirmations.add(label);
          return approve;
        },
      ),
      prompt: prompt,
      fullAccess: true,
      current: () async => true,
    );
  }

  setUp(() {
    writes.sent.clear();
    confirmations.clear();
  });
  test('全体评教按目标值排除，确认只显示剩余课程', () async {
    await run(
      [_course('高数'), _course('英语')],
      prompt: '除了高数，全部评教',
      exclude: ['高数'],
    );
    expect(confirmations.single, contains('英语'));
    expect(writes.sent.cast<EvaluationSubmitTarget>().single.kcdm, '英语');
  });
  test('全权拒绝评教终交时不发送', () async {
    await run([_course('英语')], approve: false);
    expect(confirmations, hasLength(1));
    expect(writes.sent, isEmpty);
  });
  test('全体评教的数量不符、待评缺失动作、重名或排除未命中均不放行', () async {
    await run(
      [_course('英语')],
      pagination: const FeaturePagination(
        page: 1,
        size: 10,
        total: 2,
        hasMore: false,
      ),
    );
    await run([_course('英语'), const FeatureDetail(title: '高数')]);
    await run([_course('英语', id: '甲'), _course('英语', id: '乙')]);
    await run([_course('英语')], prompt: '除了高数，全部评教', exclude: ['高数']);
    expect(confirmations, isEmpty);
    expect(writes.sent, isEmpty);
  });
}
