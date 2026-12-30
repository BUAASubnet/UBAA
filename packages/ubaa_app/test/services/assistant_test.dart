import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show AuthenticatedSession, ResourceStore;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_test_support/fake_bridge.dart'
    show FakeBridgeSessionClient;
import 'package:ubaa_test_support/recovery.dart';

import 'assistant_agenda_fakes.dart';
import 'assistant_probe_cases.dart';
import 'assistant_storage_fakes.dart';

const profile = AiModelProfile(
  consentConfirmed: true,
  id: '',
  name: '示例',
  baseUrl: 'https://one.example.org',
  model: 'demo',
);

void main() {
  late LocalAccountStateStore accounts;
  late AccountAssistant service;
  late ResourceStore resources;
  late FakeAssistantTurn turn;
  late int requests;
  late BridgeAgentConfig configSent;
  late FakeAiHistory history;
  late FakeAiMemories memories;
  late int memoryOpens;
  bool openFails = false;
  late AiModelProfile selected;
  setUp(() async {
    accounts = await savedAccounts() as LocalAccountStateStore;
    final account = (await accounts.read())!.account!;
    turn = FakeAssistantTurn();
    history = FakeAiHistory();
    memories = FakeAiMemories();
    memoryOpens = 0;
    openFails = false;
    requests = 0;
    resources = ResourceStore();
    addTearDown(resources.dispose);
    service = AccountAssistant(
      resources: resources,
      AiProfileStore(accounts.materials, account.id),
      configDir: '/fixture',
      openAgent: (config, page, handles) async {
        expect(page, same(history.lastPage));
        expect(handles.memories, same(memories));
        configSent = config;
        requests++;
        return turn;
      },
      openMemories: ({required history}) async {
        memoryOpens++;
        if (openFails) throw StateError('私有异常');
        return memories;
      },
      openHistory: ({required configDir, required accountId}) async {
        expect(accountId, account.id);
        history.opened = true;
        if (!history.opening.isCompleted) history.opening.complete();
        await history.delayOpen?.future;
        return history;
      },
      open:
          ({
            required baseUrl,
            required model,
            required apiKey,
            required options,
            required SharedAccountBinding binding,
          }) async {
            requests++;
            return turn;
          },
    );
    addTearDown(service.dispose);
    await service.save(profile, 'fixture-secret');
    selected = (await service.profiles()).single;
  });
  Future<void> switchOwner() async {
    await accounts.removeAccount((await accounts.read())!.owner!.id);
    await LocalAccountStateStore(
      accounts.materials,
    ).retain('another-fixture', retainSession: true);
  }

  probeCases(
    () => (service: service, turn: turn, selected: selected, history: history),
    switchOwner,
    () => (requests: requests, memoryOpens: memoryOpens),
  );
  test('只交付本账号搜索命中的 ID，切号丢弃在途结果', () async {
    history.delayRead = Completer<void>();
    final pending = service.searchMessages('预习');
    await history.reading.future;
    await switchOwner();
    history.delayRead!.complete();
    await expectLater(pending, throwsA(isA<AiException>()));
    expect(history.searches, ['预习']);
    expect(requests, 0);
  });

  test('清除本机 AI 数据停止请求并清空内容，不动账号与其他密钥', () async {
    final account = (await accounts.read())!.account!;
    final key = await accounts.cacheKey(account);
    final output = service
        .chat(
          '提问',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .toList();
    await turn.started.future;
    await service.clearLocalData();
    expect(turn.cancelled, isTrue);
    expect(await output, isEmpty);
    expect(history.clears, 0);
    expect(memories.clears, 0);
    expect(memories.localClears, 1);
    expect(await service.profiles(), isEmpty);
    expect((await accounts.read())!.account!.id, account.id);
    expect(await accounts.cacheKey(account), key);
    expect(requests, 1);
  });

  test('清除本机 AI 数据等待开库期间切号，不能清除任何内容', () async {
    history.delayOpen = Completer<void>();
    final pending = service.clearLocalData();
    await history.opening.future;
    await switchOwner();
    history.delayOpen!.complete();
    await expectLater(pending, throwsA(isA<AiException>()));
    expect(history.clears, 0);
    expect(memories.localClears, 0);
    expect(memories.clears, 0);
    expect(requests, 0);
  });

  test('图片只交给当前轮，历史保存原始文字不拼接附图片标签', () async {
    final bytes = base64Decode('iVBORw0KGgo=');
    final result = service
        .chat(
          '读图',
          images: [AiImageAttachment(bytes: bytes, width: 1, height: 1)],
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .toList();
    await turn.started.future;
    expect(turn.lastInput!.images!.single, bytes);
    expect(turn.lastInput!.text, '读图');
    turn.finish('回答');
    await turn.replies.close();
    await result;
    expect(history.lastPage.savedPrompt, '读图');
  });

  for (final answer in ['沙河', null]) {
    test('澄清问题通过原票据回复：$answer', () async {
      final output = service
          .chat(
            '找教室',
            conversationId: '对话',
            expectedProfile: selected,
            tools: testChatTools((event) {
              if (event is AiTaskQuestion) {
                expect(event.question, '哪个校区？');
                expect(event.options, ['学院路', '沙河']);
                expect(event.allowCustom, isTrue);
                event.respond(answer);
              }
            }),
          )
          .toList();
      await turn.started.future;
      turn.replies.add(
        BridgeAgentEvent(
          turnId: 1,
          kind: BridgeAgentEventKind.need,
          need: BridgeAgentNeed(
            ticket: BridgeAgentTicket(
              turnId: 1,
              ticketId: 2,
              authGeneration: configSent.authGeneration,
            ),
            kind: BridgeAgentNeedKind.interactiveInput,
            confirmations: const [],
            input: const BridgeInteractiveRequest(
              kind: BridgeInteractiveKind.question,
              question: '哪个校区？',
              options: ['学院路', '沙河'],
              allowCustom: true,
              conflicts: [],
            ),
          ),
        ),
      );
      final reply = await turn.interaction.future;
      expect(reply.kind, BridgeAgentReplyKind.interactiveInput);
      expect(reply.answer, answer);
      turn.finish('完成');
      await turn.replies.close();
      expect(await output, ['完成']);
    });
  }
  test('记录搜索降级时继续当前轮次，旧页面新开对话不再请求搜索', () async {
    await service.save(selected.copyWith(protocol: AiProtocol.anthropic), null);
    final pageProfile = (await service.profiles()).single;
    Future<List<String>> chat(String id) => service
        .chat(
          '查询',
          conversationId: id,
          expectedProfile: pageProfile,
          tools: testChatTools(),
          webSearch: true,
        )
        .toList();
    final first = chat('原对话');
    await turn.started.future;
    expect(turn.lastInput!.webSearch, isTrue);
    turn.replies.add(
      const BridgeAgentEvent(
        turnId: 1,
        kind: BridgeAgentEventKind.webSearchDisabled,
      ),
    );
    turn.finish('继续回答');
    expect(await first, ['继续回答']);
    expect(turn.cancelled, isFalse);
    expect(turn.released, isFalse);
    expect(requests, 1);
    final previous = turn;
    turn = FakeAssistantTurn();
    final next = chat('新对话');
    await turn.started.future;
    expect(previous.released, isTrue);
    expect(turn.lastInput!.webSearch, isFalse);
    expect((await service.profiles()).single.webSearchDisabled, isTrue);
    turn.finish('完成');
    expect(await next, ['完成']);
  });

  test('模型探测明确不支持视觉时，文字对话也禁用工具图片', () async {
    await service.save(
      selected.copyWith(
        probe: (
          vision: AiSupport.unsupported,
          reasoning: AiSupport.unknown,
          streaming: AiSupport.supported,
          tools: AiSupport.supported,
          nonStreaming: false,
        ),
      ),
      null,
    );
    final result = service
        .chat(
          '读取录播',
          conversationId: '对话',
          expectedProfile: (await service.profiles()).single,
          tools: testChatTools(),
        )
        .toList();
    await turn.started.future;
    expect(configSent.visionUnsupported, isTrue);
    turn.finish();
    await turn.replies.close();
    await result;
  });

  test('聊天绑定指定对话和记忆句柄，不预读全部记忆', () async {
    final result = service
        .chat(
          '请按我的偏好安排',
          conversationId: '复习计划',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .toList();
    await turn.started.future;
    expect(configSent.sessionId, '复习计划');
    expect(configSent.visionUnsupported, isFalse);
    expect(history.receivers, [('复习计划', selected.id)]);
    expect(memoryOpens, 1);
    expect(memories.reading.isCompleted, isFalse);
    turn.finish('请补充日期。');
    await turn.replies.close();
    expect(await result, ['请补充日期。']);
    expect(history.lastPage.savedAnswer, '请补充日期。');
    expect(history.lastPage.released, isTrue);
  });
  test('旧版服务即使与期望配置完全相同也不能直接开始聊天', () async {
    await AiProfileStore(
      accounts.materials,
      (await accounts.read())!.account!.id,
    ).save(
      AiProfile(
        id: selected.id,
        name: selected.name,
        baseUrl: selected.baseUrl,
        model: selected.model,
        apiKey: 'fixture',
        consentConfirmed: false,
      ),
    );
    await expectLater(
      service.chat(
        '取消刚才',
        conversationId: '对话',
        expectedProfile: (await service.profiles()).single,
        tools: AiTurnTools(
          onTask: (_) {},
          onCard: (_) {},
          agenda: AiAgendaTurn(session: Object(), number: 1),
        ),
      ),
      emitsError(isA<AiException>()),
    );
    expect(requests, 0);
  });
  test('个人记忆开库失败只显示安全提示，且清空失败不请求模型', () async {
    openFails = true;
    await expectLater(
      service.memories.read(),
      throwsA(
        isA<AiException>().having((e) => e.message, '提示', contains('个人记忆')),
      ),
    );
    await expectLater(service.memories.clear(), throwsA(isA<AiException>()));
    expect(requests, 0);
  });
  test('读取个人记忆中切换账号，不交付旧结果，释放句柄', () async {
    memories.pending = Completer<void>();
    final pending = service.memories.read();
    await memories.reading.future;
    await switchOwner();
    memories.pending!.complete();
    await expectLater(pending, throwsA(isA<AiException>()));
    expect(memories.released, isTrue);
    await expectLater(service.memories.clear(), throwsA(isA<AiException>()));
    expect(memoryOpens, 1);
  });
  test('缓存密钥缺失时仍可浏览历史、聊天和管理记忆', () async {
    final account = (await accounts.read())!.account!;
    await accounts.cacheKey(account);
    await accounts.materials.delete('cache-key.${account.id}');
    history.created.add(selected.id);
    expect((await service.conversations()).single.title, '示例标题');
    final pending = service
        .chat(
          '提问',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .toList();
    await turn.started.future;
    turn.finish();
    await turn.replies.close();
    await pending;
    await service.memories.save(content: '尽量简短');
    expect((await service.memories.read()).single.content, '尽量简短');
    expect(await accounts.materials.read('cache-key.${account.id}'), isNull);
  });
  test('每轮模型请求在创建时就绑定读取密钥的账号代次', () async {
    final snapshot = (await accounts.capture())!;
    final pending = service
        .chat(
          '示例',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .toList();
    await turn.started.future;
    turn.finish();
    await turn.replies.close();
    await pending;
    expect(configSent.authGeneration, snapshot.state.generation);
    expect(configSent.accountId, snapshot.state.account!.id);
    await switchOwner();
    await expectLater(
      service
          .chat(
            '切号后提问',
            conversationId: '对话',
            expectedProfile: selected,
            tools: testChatTools(),
          )
          .drain<void>(),
      throwsA(isA<AiException>()),
    );
  });
  test('共享材料切号后，旧助手不能读取、清空或外发历史', () async {
    await service.createConversation('示例', serviceId: selected.id);
    await switchOwner();
    await expectLater(service.conversations(), throwsA(isA<AiException>()));
    await expectLater(
      service.clearConversations(),
      throwsA(isA<AiException>()),
    );
    await expectLater(
      service
          .chat(
            '提问',
            expectedProfile: selected,
            tools: testChatTools(),
            conversationId: '对话',
          )
          .drain<void>(),
      throwsA(isA<AiException>()),
    );
    expect(history.clears, 0);
    expect(history.receivers, isEmpty);
    expect(requests, 0);
  });
  test('本机历史读取期间切号，不交付旧账号结果', () async {
    await service.createConversation('示例', serviceId: selected.id);
    history.delayRead = Completer<void>();
    final pending = service.conversations();
    await history.reading.future;
    await switchOwner();
    history.delayRead!.complete();
    await expectLater(pending, throwsA(isA<AiException>()));
  });
  test('等待开库时撤销账号，不能继续清空', () async {
    history.delayOpen = Completer<void>();
    final pending = service.clearConversations();
    await history.opening.future;
    await switchOwner();
    history.delayOpen!.complete();
    await expectLater(pending, throwsA(isA<AiException>()));
    expect(history.clears, 0);
  });
  test('配置不可解码时仍能管理本账号历史', () async {
    final id = (await accounts.read())!.account!.id;
    await accounts.materials.write(
      LocalAccountStateStore.aiProfilesKey(id),
      'invalid',
    );
    await expectLater(service.profiles(), throwsA(isA<AiException>()));
    await service.clearConversations();
    expect(history.clears, 1);
  });
  test('作用域重绑取消旧请求，新助手沿用原服务并重新打开账号历史', () async {
    final snapshot = (await accounts.capture())!;
    final account = snapshot.state.account!;
    final resources = ResourceStore();
    addTearDown(resources.dispose);
    final scope = AuthenticatedSession(
      accountKey: 'fixture',
      offline: ValueNotifier(false),
      account: account,
      client: FakeBridgeSessionClient(),
      store: resources,
      sharedSnapshot: snapshot,
      assistant: service,
    );
    addTearDown(scope.dispose);
    final id = (await service.profiles()).single.id;
    await service.createConversation('重认证前', serviceId: selected.id);
    final pending = service
        .chat(
          '提问',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .toList();
    await turn.started.future;
    await accounts.retain(account.username, retainSession: false);
    final binding = await accounts.bindSnapshot(
      (await accounts.capture())!,
      requireRestore: false,
    );
    scope.rebindAfterReauth(binding);
    expect(scope.assistant!.open, same(service.open));
    expect(turn.cancelled, isTrue);
    expect(await pending, isEmpty);
    expect(history.revoked, isTrue);
    expect(history.released, isTrue);
    await expectLater(
      service
          .chat(
            '新提问',
            conversationId: '对话',
            expectedProfile: selected,
            tools: testChatTools(),
          )
          .toList(),
      completion(isEmpty),
    );
    expect(requests, 1);
    history = FakeAiHistory();
    expect((await scope.assistant!.profiles()).single.id, id);
    expect(
      await scope.assistant!.createConversation('重认证后', serviceId: selected.id),
      '对话',
    );
  });
  test('更换收件地址不会把原服务的对话交给新服务', () async {
    final old = (await service.profiles()).single;
    await service.createConversation('示例标题', serviceId: selected.id);
    expect(history.opened, isTrue);
    final changed = AiModelProfile(
      consentConfirmed: true,
      id: old.id,
      name: old.name,
      baseUrl: 'https://two.example.org',
      model: old.model,
    );
    await service.save(changed, 'different-key');
    final next = (await service.profiles()).single;
    expect(next.id, isNot(old.id));
    await service.createConversation('另一条对话', serviceId: next.id);
    expect(history.created, [old.id, next.id]);
    expect(history.clears, 0);
    await service.delete(next.id);
    expect(history.clears, 0);
    expect((await service.conversations()).single.serviceId, old.id);
    await service.clearConversations();
    expect(history.clears, 1);
    service.dispose();
    expect(history.revoked, isTrue);
    expect(history.released, isTrue);
  });
  test('展示后切换服务，续聊不能沿用旧快照请求新接收方', () async {
    await service.save(profile, 'another-key');
    expect((await service.profiles()).first.id, isNot(selected.id));
    await expectLater(
      service
          .chat(
            '问题',
            expectedProfile: selected,
            tools: testChatTools(),
            conversationId: '对话',
          )
          .drain<void>(),
      throwsA(isA<AiException>()),
    );
    expect(history.receivers, isEmpty);
    expect(requests, 0);
  });
  test('修改模型配置后释放已结束对话的上下文', () async {
    final answer = service
        .chat(
          '测试',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .toList();
    await turn.started.future;
    turn.finish('回答');
    await turn.replies.close();
    expect(await answer, ['回答']);
    expect(turn.released, isFalse);
    await service.save(selected, 'new-fixture-secret');
    expect(turn.released, isTrue);
  });
  test('编辑连接地址后，测试连接不能把旧密钥发送给新服务', () async {
    final old = (await service.profiles()).single;
    final changed = AiModelProfile(
      consentConfirmed: true,
      id: old.id,
      name: old.name,
      baseUrl: 'https://two.example.org',
      model: old.model,
    );
    await expectLater(service.test(changed, null), throwsA(isA<AiException>()));
    expect(requests, 0);
  });
  test('退出后立即中断等待中的回答，旧页面无法发起新任务', () async {
    final answer = service
        .chat(
          '测试',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .toList();
    await turn.started.future;
    service.dispose();
    expect(turn.cancelled, isTrue);
    expect(await answer, isEmpty);
    expect(turn.released, isTrue);
    expect(
      await service
          .chat(
            '新提问',
            conversationId: '对话',
            expectedProfile: selected,
            tools: testChatTools(),
          )
          .toList(),
      isEmpty,
    );
    expect(requests, 1);
  });
  test('用户停止等待时不必等模型返回下一段', () async {
    final sub = service
        .chat(
          '提问',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .listen((_) {});
    await turn.started.future;
    await sub.cancel();
    expect(turn.cancelled, isTrue);
  });
  test('服务限流只在结束回执交付安全提示', () async {
    final events = <AiTaskEvent>[];
    final done = service
        .chat(
          '提问',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(events.add),
        )
        .toList();
    await turn.started.future;
    final check = expectLater(
      done,
      throwsA(
        isA<AiException>().having(
          (error) => error.message,
          '提示',
          contains('限流'),
        ),
      ),
    );
    turn.replies.add(
      BridgeAgentEvent(
        turnId: 1,
        kind: BridgeAgentEventKind.finished,
        failure: BridgeAiFailure.rateLimited,
      ),
    );
    await check;
  });
  test('只向界面交付安全错误，不带服务异常原文', () async {
    final stream = service.chat(
      '提问',
      conversationId: '对话',
      expectedProfile: selected,
      tools: testChatTools(),
    );
    final done = expectLater(
      stream,
      emitsInOrder([
        emitsError(
          isA<AiException>().having(
            (e) => e.message,
            '错误',
            isNot(contains('fixture-secret')),
          ),
        ),
        emitsDone,
      ]),
    );
    await turn.started.future;
    turn.replies.addError(StateError('fixture-secret'));
    await turn.replies.close();
    await done;
    expect(turn.cancelled, isTrue);
  });

  for (final (issue, status, expectedText) in [
    (ProviderIssue.endpoint, 404, '未找到接口'),
    (ProviderIssue.parameters, 400, '不接受请求参数'),
  ]) {
    test('聊天失败事件在应用层保留 providerIssue 与 httpStatus（HTTP $status）', () async {
      final done = service
          .chat(
            '提问',
            conversationId: '对话',
            expectedProfile: selected,
            tools: testChatTools(),
          )
          .drain<void>();
      await turn.started.future;
      final check = expectLater(
        done,
        throwsA(
          isA<AiException>()
              .having((error) => error.providerIssue, '分类', issue.name)
              .having((error) => error.httpStatus, '状态码', status)
              .having((error) => error.issueId, '问题编号', isNotNull)
              .having((error) => error.message, '提示', contains(expectedText)),
        ),
      );
      turn.replies.add(
        BridgeAgentEvent(
          turnId: 1,
          kind: BridgeAgentEventKind.finished,
          failure: BridgeAiFailure.configuration,
          providerIssue: issue,
          httpStatus: status,
        ),
      );
      await turn.replies.close();
      await check;
      final row = resources.diagnostics.records.single.toJson();
      expect(row['status'], status);
      expect(row['reason'], issue.name);
      expect(row['latency_ms'], isNonNegative);
      expect(
        resources.diagnostics.exportText(),
        isNot(matches('提问|fixture-secret|one.example.org')),
      );
    });
  }

  test('有写回执的轮次在停止中断时落盘保存', () async {
    await service.createConversation('新建目录', serviceId: selected.id);
    final first = service
        .chat(
          '建文件夹并分享',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .listen((_) {});
    await turn.started.future;
    turn.replies.add(
      BridgeAgentEvent(
        turnId: 1,
        kind: BridgeAgentEventKind.card,
        card: BridgeAgentCard(
          kind: BridgeAgentCardKind.receipt,
          title: '个人云盘 / 编译实验报告',
          receipt: BridgeAgentReceiptView(
            actionLabel: '新建文件夹',
            tool: 'files_manage_drive',
            operation: 1,
            target: '个人云盘 / 编译实验报告',
            state: BridgeAgentWriteState.succeeded,
          ),
        ),
      ),
    );
    await pumpEventQueue();
    await first.cancel();
    await turn.replies.close();
    await pumpEventQueue();
    expect(history.lastPage.savedPrompt, '建文件夹并分享');
    expect(history.lastPage.savedAnswer, contains('新建文件夹「个人云盘 / 编译实验报告」已核实生效'));
    expect(history.lastPage.savedOutcomes, hasLength(1));
    expect(history.lastPage.savedOutcomes.single.actionLabel, '新建文件夹');
  });

  test('无写回执的轮次在停止中断时不写脏历史', () async {
    await service.createConversation('查询', serviceId: selected.id);
    final sub = service
        .chat(
          '只查不写然后停止',
          conversationId: '对话',
          expectedProfile: selected,
          tools: testChatTools(),
        )
        .listen((_) {});
    await turn.started.future;
    await sub.cancel();
    await turn.replies.close();
    await pumpEventQueue();
    expect(history.lastPage.savedPrompt, isNull);
    expect(history.lastPage.savedOutcomes, isEmpty);
  });
}
