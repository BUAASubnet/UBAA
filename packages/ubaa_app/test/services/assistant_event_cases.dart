import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'assistant_agenda_fakes.dart';

void executionCases(
  ({AccountAssistant service, FakeAssistantTurn turn, AiModelProfile selected})
  Function()
  fixture,
  Future<void> Function() switchOwner,
  int Function() campusBinds,
  List<int>? Function() memoryKey,
) {
  const saved = BridgeAiChunk(
    text: '',
    event: BridgeAiEvent(
      activity: BridgeAiActivity.memory,
      phase: BridgeAiPhase.saved,
    ),
  );
  test('记忆真实落库才通知跟进，工具事件和模型正文分开交付', () async {
    final (:service, :turn, :selected) = fixture();
    final events = <(AiActivity, AiPhase)>[];
    var changes = 0;
    final subscription = service.memories.changes.listen((_) => changes++);
    addTearDown(subscription.cancel);
    final text = service
        .chat(
          '请记住我的自习时间',
          expectedProfile: selected,
          conversationId: '对话',
          tools: AiTurnTools(
            onCard: (_) => fail('事件不能生成卡片'),
            decide: (_) async => 0,
            onEvent: (activity, phase) => events.add((activity, phase)),
          ),
        )
        .toList();
    await turn.started.future;
    turn.replies.add(const BridgeAiChunk(text: '已记住。'));
    turn.replies.add(
      const BridgeAiChunk(
        text: '',
        event: BridgeAiEvent(
          activity: BridgeAiActivity.memory,
          phase: BridgeAiPhase.started,
        ),
      ),
    );
    turn.replies.add(saved);
    turn.replies.add(
      const BridgeAiChunk(
        text: '',
        event: BridgeAiEvent(
          activity: BridgeAiActivity.memory,
          phase: BridgeAiPhase.completed,
        ),
      ),
    );
    await turn.replies.close();
    expect(await text, ['已记住。']);
    expect(changes, 1);
    expect(events, [
      (AiActivity.assistant, AiPhase.started),
      (AiActivity.memory, AiPhase.started),
      (AiActivity.memory, AiPhase.saved),
      (AiActivity.memory, AiPhase.completed),
      (AiActivity.assistant, AiPhase.completed),
    ]);
  });
  test('切号后到达的记忆回执既不交给界面，也不唤醒跟进', () async {
    final (:service, :turn, :selected) = fixture();
    final subscription = service.memories.changes.listen((_) => fail('跨账号通知'));
    addTearDown(subscription.cancel);
    final events = <AiPhase>[];
    final reply = service
        .chat(
          '请记住我的自习时间',
          expectedProfile: selected,
          conversationId: '对话',
          tools: AiTurnTools(
            onCard: (_) {},
            decide: (_) async => 0,
            onEvent: (_, phase) => events.add(phase),
          ),
        )
        .toList();
    await turn.started.future;
    await switchOwner();
    final rejected = expectLater(reply, throwsA(isA<AiException>()));
    turn.replies.add(saved);
    await turn.replies.close();
    await rejected;
    expect(events, [AiPhase.started, AiPhase.failed]);
  });
  for (final granted in [false, true]) {
    test('普通聊天就地请求校园许可，只有同意才继续原问题：$granted', () async {
      const prompt = '我明天有哪些课，分别在哪上？';
      final (:service, :turn, :selected) = fixture();
      final phases = <AiPhase>[];
      var asked = 0;
      final answer = service
          .chat(
            prompt,
            expectedProfile: selected,
            tools: AiTurnTools(
              onEvent: (activity, phase) {
                if (activity == AiActivity.campus) phases.add(phase);
              },
              agenda: AiAgendaTurn(
                session: Object(),
                number: 1,
                confirm: (_, _) async => fail('不能发起写入'),
                onReceipt: (_, _) => fail('不能伪造回执'),
              ),
              onCard: (_) {},
              requestCampus: (chooseCampus) async {
                expect(chooseCampus, isFalse);
                expect(campusBinds(), 0);
                asked++;
                return granted ? (campus: AiCampus.shahe) : null;
              },
            ),
          )
          .toList();
      await turn.started.future;
      await turn.replies.close();
      expect((await answer).single, granted ? '已查询' : contains('没有查询'));
      expect(asked, 1);
      expect(campusBinds(), granted ? 1 : 0);
      expect(turn.prompts, [prompt, if (granted) prompt]);
      expect(memoryKey(), isNull);
      expect(phases, [
        AiPhase.confirmation,
        granted ? AiPhase.authorized : AiPhase.declined,
      ]);
    });
  }
}
