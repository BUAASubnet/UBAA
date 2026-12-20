import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';
import '../assistant_agenda_fakes.dart';
import '../assistant_storage_fakes.dart';

void main() {
  test('步骤独立交付，正文重置后只保存最终回答', () async {
    final accounts = await savedAccounts() as MobileAccountStateStore;
    final account = (await accounts.read())!.account!;
    final turn = FakeAssistantTurn();
    final history = FakeAiHistory();
    final service = AccountAssistant(
      AiProfileStore(accounts.materials, account.id),
      configDir: '/fixture',
      checkInput: ({required text}) => false,
      capture: (binding) async => FakeAccount(),
      openAgent: (scope, config, history, handles) async => turn,
      openHistory: ({required configDir, required accountId}) async => history,
      openMemories:
          ({required history, required binding, required accountKey}) async =>
              FakeAiMemories(),
    );
    addTearDown(service.dispose);
    await service.save(
      const AiModelProfile(
        consentConfirmed: true,
        id: '',
        name: '示例',
        baseUrl: 'https://one.example.org',
        model: 'demo',
      ),
      'fixture-secret',
    );
    final events = <AiTaskEvent>[];
    final output = service
        .chat(
          '测试',
          conversationId: '对话',
          expectedProfile: (await service.profiles()).single,
          tools: testChatTools(events.add),
        )
        .toList();
    await turn.started.future;
    turn.replies.add(
      BridgeAgentEvent(
        turnId: BigInt.one,
        kind: BridgeAgentEventKind.reasoningDelta,
        text: '仅本轮思考',
      ),
    );
    final read = BridgeAiHistoryCard(
      kind: BridgeAiHistoryCardKind.loans,
      fetchedAtMs: 123,
      linked: false,
      rows: const [
        BridgeHistoryRow(
          title: '图书甲',
          subtitle: '主馆',
          badge: '已逾期',
          notArranged: false,
        ),
      ],
    );
    for (final card in [
      BridgeAgentCard(
        kind: BridgeAgentCardKind.read,
        title: '',
        items: const [],
        read: read,
      ),
      BridgeAgentCard(
        kind: BridgeAgentCardKind.receipt,
        title: '图书甲',
        items: const [],
        receipt: BridgeAgentReceiptView(
          tool: 'renew_library_loans',
          operation: BigInt.one,
          target: '图书甲',
          state: BridgeAgentWriteState.succeeded,
          receiptRef: 'receipt_1',
        ),
      ),
    ]) {
      turn.replies.add(
        BridgeAgentEvent(
          turnId: BigInt.one,
          kind: BridgeAgentEventKind.card,
          card: card,
        ),
      );
    }
    turn.replies.add(
      BridgeAgentEvent(
        turnId: BigInt.one,
        kind: BridgeAgentEventKind.textDelta,
        text: '过渡',
      ),
    );
    for (final state in [
      BridgeAgentToolStepState.running,
      BridgeAgentToolStepState.failed,
    ]) {
      turn.replies.add(
        BridgeAgentEvent(
          turnId: BigInt.one,
          kind: BridgeAgentEventKind.toolStep,
          toolStep: BridgeAgentToolStep(
            stepId: BigInt.two,
            title: '查询课表',
            summary: '本周',
            state: state,
            detail: state == BridgeAgentToolStepState.failed ? '暂不可用' : null,
          ),
        ),
      );
      if (state == BridgeAgentToolStepState.running) {
        turn.replies.add(
          BridgeAgentEvent(
            turnId: BigInt.one,
            kind: BridgeAgentEventKind.textReset,
          ),
        );
      }
    }
    turn.finish('完成');
    await turn.replies.close();
    expect(await output, ['过渡', '完成']);
    expect(history.lastPage.savedAnswer, '完成');
    expect(history.lastPage.savedReads.single, read);
    expect(history.lastPage.savedOutcomes.single.target, '图书甲');
    expect(events.whereType<AiReasoningDelta>().single.text, '仅本轮思考');
    final row = events.whereType<AiReadCard>().single.card.rows.single;
    expect(row.title, '图书甲');
    expect(row.subtitle, '主馆');
    expect(row.badge, '已逾期');
    expect(events.whereType<AiTextReset>(), hasLength(1));
    final steps = events.whereType<AiToolStep>();
    expect(steps.map((step) => step.state), [
      AiToolStepState.running,
      AiToolStepState.failed,
    ]);
    expect(steps.last.stepId, BigInt.two);
    expect(steps.last.title, '查询课表');
    expect(steps.last.summary, '本周');
    expect(steps.last.detail, '暂不可用');
  });
}
