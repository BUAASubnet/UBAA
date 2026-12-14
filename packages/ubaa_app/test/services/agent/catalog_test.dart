import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/bridge_adapter.dart'
    show RequestCancellation;
import 'package:ubaa_app/src/services/agent/adapters/catalog_adapter.dart';
import 'package:ubaa_app/src/services/agent/host_resources.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import '../business_fixture.dart';

const _evaluation = FeatureResult.success(
  resolvedRoute: ConnectionMode.direct,
  details: [
    FeatureDetail(
      title: '物理',
      presentation: EvaluationCoursePresentation(
        courseId: 'course',
        isEvaluated: false,
      ),
      actions: [
        EvaluationSubmitAction(
          eligibility: ActionEligibility.allowed,
          target: EvaluationSubmitTarget(
            rwid: 'rw',
            wjid: 'wj',
            kcdm: 'course',
          ),
        ),
      ],
    ),
  ],
);

class _Client extends FakeBridgeSessionClient {
  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    expect(forceRefresh, isTrue);
    if (id == CoreSlotId.ygdk) {
      return businessPage(const [
        FeatureDetail(
          title: '长跑',
          presentation: YgdkItemPresentation(itemId: 2, name: '长跑'),
          actions: [
            YgdkSubmitAction(
              classifyId: 1,
              itemId: 2,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ]);
    }
    expect(id, CoreSlotId.evaluation);
    return _evaluation;
  }
}

class _Fixture {
  final store = ResourceStore();
  final resources = AgentHostResourceStore();
  final writes = HandoffWrites();
  final client = _Client();
  final sent = <String>[];
  late final AgentCatalogAdapter adapter;
  _Fixture() {
    store.attachClient(client, accountId: client.accountId);
    store.accountScopeSnapshot = const AccountScope(
      academic: StudentKind.undergraduate,
      detectedCampus: CampusArea.beijing,
    );
    addTearDown(client.dispose);
    addTearDown(store.dispose);
    addTearDown(resources.close);
    adapter = AgentCatalogAdapter(
      store,
      client,
      writes,
      AiBusinessInteraction(
        choose: (_) => throw StateError('未预期选择'),
        confirm: (_, _) => throw StateError('不能重复确认'),
        sport: (items) async => YgdkSubmitInput(
          action: items.single.action<YgdkSubmitAction>()!,
          startTime: '09:00',
          endTime: '10:00',
          shareToSquare: false,
          photo: const YgdkPhotoInput(
            bytes: [0],
            fileName: 'private.png',
            mimeType: 'image/png',
          ),
        ),
        files: (kind, current, {criteria}) async {
          final accepted = await criteria!.confirmPrepared!('打印讲义，共两份');
          if (accepted) sent.add(kind.name);
          return (
            outcome: accepted
                ? AiFileOutcome.completed
                : AiFileOutcome.cancelled,
            summary: '/tmp/private',
          );
        },
      ),
      (plan, valid) async {
        if (!await plan.confirm!('切换深色模式')) return null;
        sent.add(plan.command.name);
        return AiToolCard(
          title: '设置',
          range: '本机',
          rows: const [],
          coverage: const [],
          unknown: false,
          status: AiTaskLocalStatus.applied,
        );
      },
      () => client.accountId,
    );
  }
  Future<BridgeAgentReply> call(
    BridgeCatalogRequest request, {
    BridgeCatalogPrepared? submit,
  }) => adapter.call(
    BridgeAgentHostCall(
      kind: submit != null
          ? BridgeAgentHostKind.submit
          : request.action == null
          ? BridgeAgentHostKind.read
          : BridgeAgentHostKind.prepare,
      catalog: request,
      hostResourceToken: submit?.hostResourceToken,
      submitToken: submit == null ? null : BigInt.one,
    ),
    resources,
    () async => true,
  );
}

void main() {
  test('单门评教复核原目标，未知结果不重发', () async {
    final fixture = _Fixture();
    fixture.store.evaluation.seed(
      _evaluation,
      updatedAt: fixture.store.currentTimestamp(),
    );
    final rows = await fixture.call(
      const BridgeCatalogRequest(scope: BridgeCatalogScope.evaluations),
    );
    final target = rows.catalogPage!.items.single;
    expect(target.title, '物理');
    final request = BridgeCatalogRequest(
      action: BridgeCatalogAction.submitEvaluation,
      scope: BridgeCatalogScope.evaluations,
      target: target.key,
    );
    final form = (await fixture.call(request)).catalogPrepared!;
    expect(fixture.writes.sent, isEmpty);
    expect(
      (await fixture.call(request, submit: form)).outcome!.kind,
      BridgeWriteOutcomeKind.unknown,
    );
    expect(
      (await fixture.call(request, submit: form)).outcome!.kind,
      BridgeWriteOutcomeKind.rejected,
    );
    expect(fixture.writes.sent, hasLength(1));
  });
  test('阳光进度读取学校统计，不从记录列表推算', () async {
    final fixture = _Fixture();
    fixture.store.ygdk.seed(
      const FeatureResult.success(
        overview: YgdkOverview(
          termCount: 4,
          termTarget: 10,
          classifyId: 1,
          classifyName: '运动',
          defaultItemId: 2,
          defaultItemName: '长跑',
        ),
      ),
      updatedAt: fixture.store.currentTimestamp(),
    );
    final result = await fixture.call(
      const BridgeCatalogRequest(scope: BridgeCatalogScope.exerciseProgress),
    );
    expect(result.catalogPage!.items.single.summary, '4 / 10 次');
  });
  test('打卡照片只留在宿主，轮次结束后令牌失效', () async {
    final fixture = _Fixture();
    const request = BridgeCatalogRequest(
      action: BridgeCatalogAction.exerciseCheckin,
      input: BridgeCatalogInput.photo,
    );
    final form = (await fixture.call(request)).catalogPrepared!;
    expect(form.confirmation.target, contains('长跑'));
    expect(form.confirmation.target, isNot(contains('private.png')));
    expect(form.hostResourceToken, startsWith('resource_'));
    fixture.resources.close();
    final result = await fixture.call(request, submit: form);
    expect(result.outcome!.kind, BridgeWriteOutcomeKind.rejected);
    expect(fixture.writes.sent, isEmpty);
  });
  test('云打印先选文件再确认，宿主摘要不外发', () async {
    final fixture = _Fixture();
    const request = BridgeCatalogRequest(
      action: BridgeCatalogAction.printSubmit,
    );
    final form = (await fixture.call(request)).catalogPrepared!;
    expect(form.confirmation.consequence, contains('两份'));
    expect(fixture.sent, isEmpty);
    final reply = await fixture.call(request, submit: form);
    expect(reply.outcome!.kind, BridgeWriteOutcomeKind.verified);
    expect(reply.outcome!.reason, isNull);
    expect(fixture.sent, ['printUpload']);
  });
  test('设置只允许白名单，取消释放表单且不能提交', () async {
    final fixture = _Fixture();
    await expectLater(
      fixture.call(
        const BridgeCatalogRequest(
          action: BridgeCatalogAction.updateSetting,
          setting: 'theme',
          value: 'clearCache',
        ),
      ),
      throwsFormatException,
    );
    const request = BridgeCatalogRequest(
      action: BridgeCatalogAction.updateSetting,
      setting: 'theme',
      value: 'dark',
    );
    final form = (await fixture.call(request)).catalogPrepared!;
    expect(fixture.sent, isEmpty);
    fixture.resources.close();
    expect(
      (await fixture.call(request, submit: form)).outcome!.kind,
      BridgeWriteOutcomeKind.rejected,
    );
    expect(fixture.sent, isEmpty);
    final next = _Fixture();
    final active = (await next.call(request)).catalogPrepared!;
    expect(
      (await next.call(request, submit: active)).outcome!.kind,
      BridgeWriteOutcomeKind.verified,
    );
    expect(next.sent, ['dark']);
  });
}
