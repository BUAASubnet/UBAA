import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'assistant_agenda_fakes.dart';
import 'assistant_storage_fakes.dart';

void probeCases(
  ({
    AccountAssistant service,
    FakeAssistantTurn turn,
    AiModelProfile selected,
    FakeAiHistory history,
  })
  Function()
  fixture,
  Future<void> Function() switchOwner,
  ({int requests, int campus, List<int>? key}) Function() counts,
) {
  for (final prompt in [
    'fn login(password: &str) -> bool { !password.is_empty() }',
    "API_KEY = os.getenv('MODEL_KEY')",
  ]) {
    for (final id in [null, '对话']) {
      test('普通和临时聊天不把编程示例当作办理参数：$id $prompt', () async {
        final (:service, :turn, :selected, history: _) = fixture();
        final result = service
            .chat(prompt, expectedProfile: selected, conversationId: id)
            .toList();
        turn.replies.add(const BridgeAiChunk(text: '解释'));
        turn.replies.close();
        expect(await result, ['解释']);
        expect(turn.prompts, [prompt]);
      });
    }
  }
  test('独立办理仍拒绝身份和文件参数', () async {
    final (:service, :selected, history: _, turn: _) = fixture();
    final tools = AiTurnTools(
      onCard: (_) {},
      business: AiBusinessInteraction(
        choose: (_) async => null,
        confirm: (_, _) async => false,
      ),
    );
    for (final prompt in ['我的学号是12345678', '上传 /tmp/demo.txt', '提取码 1234']) {
      await expectLater(
        service
            .chat(prompt, expectedProfile: selected, tools: tools)
            .drain<void>(),
        throwsA(isA<AiException>()),
      );
    }
    expect(counts().requests, 0);
  });
  test('测试模型连接不绑定个人记忆', () async {
    final (:service, :turn, :selected, :history) = fixture();
    final result = service.test(selected, null);
    await turn.started.future;
    expect(counts().key, isNull);
    expect(turn.decide, isNull);
    expect(turn.probes, 1);
    expect(history.opened, isFalse);
    expect(counts().campus, 0);
    turn.capability.complete(
      const BridgeAiCapabilities(
        streaming: true,
        tools: false,
        nonStreaming: false,
        toolFailure: BridgeAiProviderIssue.rateLimited,
      ),
    );
    final report = await result;
    expect(report.streaming, isTrue);
    expect(report.tools, isFalse);
    expect(report.toolIssue, contains('限流'));
    expect(turn.released, isTrue);
  });
  test('其他模型的自定义密钥不进入标题、通知、课堂或续聊，授权保持不变', () async {
    final (:service, :history, selected: _, turn: _) = fixture();
    const other = AiModelProfile(
      id: '',
      name: '另一个服务',
      baseUrl: 'https://two.example.org',
      model: 'demo',
    );
    await service.save(other, 'other-demo-key');
    final current = (await service.profiles()).first;
    const raw = '请整理 fixture-secret 这段话';
    final blocked = throwsA(
      isA<AiException>().having((e) => e.message, '安全提示', contains('密钥')),
    );
    await expectLater(
      service.createConversation(raw, serviceId: current.id),
      blocked,
    );
    await expectLater(service.renameConversation('对话', raw), blocked);
    await expectLater(service.draft(raw, expectedProfile: current), blocked);
    await expectLater(
      service
          .askRecording(
            const RecordingStudyRequest(
              courseId: 'demo',
              subId: 's',
              resourceGuid: 'r',
              task: RecordingStudyTask.question,
              prompt: raw,
            ),
            expectedProfile: current,
          )
          .drain<void>(),
      blocked,
    );
    await expectLater(
      service
          .chat(
            raw,
            expectedProfile: current,
            conversationId: '对话',
            authorizedRevision: 42,
          )
          .drain<void>(),
      blocked,
    );
    expect(history.created, isEmpty);
    expect(history.authorized, isEmpty);
    expect(counts().requests, 0);
  });
  test('连接测试收到普通文本时保留结果并说明流式不兼容', () async {
    final (:service, :turn, :selected, history: _) = fixture();
    final pending = service.test(selected, null);
    await turn.started.future;
    turn.capability.complete(
      const BridgeAiCapabilities(
        streaming: false,
        tools: true,
        nonStreaming: true,
        streamFailure: BridgeAiProviderIssue.configuration,
      ),
    );
    final report = await pending;
    expect(report.streamIssue, contains('流式'));
    expect(report.tools, isTrue);
  });
  test('模型能力检测不能交付切换账号前的晚到结果', () async {
    final (:service, :turn, :selected, history: _) = fixture();
    final pending = service.test(selected, null);
    await turn.started.future;
    await switchOwner();
    turn.capability.complete(
      const BridgeAiCapabilities(
        streaming: true,
        tools: true,
        nonStreaming: false,
      ),
    );
    await expectLater(pending, throwsA(isA<AiException>()));
    expect(turn.released, isTrue);
  });
}
