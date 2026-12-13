import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/ubaa_app.dart' show AccountSessionScope, ResourceStore;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/fake_bridge.dart'
    show FakeBridgeSessionClient;
import 'package:ubaa_test_support/recovery.dart';

import 'assistant_agenda_fakes.dart';
import 'assistant_probe_cases.dart';
import 'assistant_storage_fakes.dart';

const profile = AiModelProfile(
  id: '',
  name: '示例',
  baseUrl: 'https://one.example.org',
  model: 'demo',
);

void main() {
  late SecureLocalAccountStore accounts;
  late AccountAssistant service;
  late ResourceStore recordStore;
  late FakeAssistantTurn turn;
  late int requests;
  late FakeAiHistory history;
  late FakeAiMemories memories;
  List<int>? memoryKey;
  bool openFails = false;
  late AiModelProfile selected;
  SharedAccountBinding? captured;
  setUp(() async {
    accounts = await savedAccounts() as SecureLocalAccountStore;
    final account = (await accounts.read())!.account!;
    turn = FakeAssistantTurn();
    history = FakeAiHistory();
    memories = FakeAiMemories();
    memoryKey = null;
    openFails = false;
    captured = null;
    requests = 0;
    final client = FakeBridgeSessionClient();
    recordStore = ResourceStore(client: client);
    addTearDown(recordStore.dispose);
    service = AccountAssistant(
      AiProfileStore(accounts.materials, account.id),
      records: AssistantRecords(recordStore, client),
      configDir: '/fixture',
      checkInput: ({required text}) => false,
      temporary: FakeAiPage.new,
      openMemories:
          ({required history, required binding, required accountKey}) async {
            expect(binding.account.id, account.id);
            memoryKey = accountKey;
            expect(accountKey, hasLength(32));
            expect(accountKey.any((b) => b != 0), isTrue);
            if (openFails) throw StateError('私有异常');
            return memories;
          },
      openHistory: ({required configDir, required accountId}) async {
        expect(accountId, account.id);
        history.opened = true;
        history.opening.complete();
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
            captured = binding;
            requests++;
            return turn;
          },
    );
    addTearDown(service.dispose);
    await service.save(profile, 'fixture-secret');
    selected = (await service.profiles()).single;
  });
  Future<void> switchOwner() async {
    await SecureLocalAccountStore(
      accounts.materials,
    ).retain('another-fixture', retainSession: true);
  }

  probeCases(
    () => (service: service, turn: turn, selected: selected, history: history),
    switchOwner,
    () => (requests: requests, key: memoryKey),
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

  test('仅成功更新记忆才通知跟进，清除助手数据也撤销提醒', () async {
    var changes = 0;
    final sub = service.memories.changes.listen((_) {
      changes++;
    });
    addTearDown(sub.cancel);
    await service.memories.setEnabled(false);
    await service.memories.clear();
    await service.clearLocalData();
    openFails = true;
    await expectLater(service.memories.clear(), throwsA(isA<AiException>()));
    await Future<void>.delayed(Duration.zero);
    expect(changes, 3);
    expect(requests, 0);
  });

  test('目标学习字段按类型往返，旧记忆未设置的字段保持为空', () async {
    await service.memories.save(
      kind: AiMemoryKind.goal,
      topic: '高数',
      text: '原文',
      study: const AiMemoryStudy(
        dueDate: '2028-03-05',
        progress: 60,
        status: AiGoalStatus.paused,
        followUp: true,
      ),
    );
    expect(memories.study?.status, BridgeAiGoalStatus.paused);
    final study = (await service.memories.read()).items.single.study!;
    expect(study.progress, 60);
    expect(study.status, AiGoalStatus.paused);
    expect(study.dueDate, '2028-03-05');
    expect(study.followUp, isTrue);
    expect(study.course, isNull);
    expect(requests, 0);
  });

  test('清除本机 AI 数据停止请求、关闭记忆并清空内容，不动账号与其他密钥', () async {
    final account = (await accounts.read())!.account!;
    final key = await accounts.cacheKey(account);
    await accounts.materials.write('fixture-sync', 'unchanged');
    final output = service
        .chat('临时', expectedProfile: selected, tools: testChatTools())
        .toList();
    await turn.started.future;
    await service.clearLocalData();
    expect(turn.cancelled, isTrue);
    expect(await output, isEmpty);
    expect(history.clears, 0);
    expect(memories.clears, 0);
    expect(memories.localClears, 1);
    expect(memories.enabled, isFalse);
    expect(memoryKey!, everyElement(0));
    expect(await service.profiles(), isEmpty);
    expect((await accounts.read())!.account!.id, account.id);
    expect(await accounts.cacheKey(account), key);
    expect(await accounts.materials.read('fixture-sync'), 'unchanged');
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

  const question = RecordingStudyRequest(
    courseId: 'c',
    subId: 's',
    resourceGuid: 'g',
    task: RecordingStudyTask.question,
    prompt: '什么是矩阵？',
    transcript: ClassroomTranscript(
      segments: [
        ClassroomTranscriptSegment(beginMs: 10, endMs: 2000, text: '矩阵'),
      ],
    ),
  );
  test('课堂问答使用已确认的模型，保留引用时间精度但不落库', () async {
    final result = service
        .askRecording(question, expectedProfile: selected)
        .single;
    await turn.started.future;
    expect(turn.recording!.resourceGuid, 'g');
    expect(turn.recording!.task, BridgeRecordingTask.question);
    turn.response.complete(
      BridgeRecordingReply(
        answer: '示例 [1]',
        citations: [
          BridgeRecordingCitation(
            number: BigInt.one,
            source: '逐字稿',
            beginMs: BigInt.from(4012),
            excerpt: '示例',
          ),
        ],
      ),
    );
    final reply = await result;
    expect(reply.citations.single.beginMs, 4012);
    expect(reply.answer, '示例 [1]');
    expect(history.opened, isFalse);
    expect(turn.released, isTrue);
  });
  test('回放问答不打开历史，换号后丢弃晚到的模型回复', () async {
    final result = service
        .askRecording(question, expectedProfile: selected)
        .single;
    await turn.started.future;
    expect(
      turn.recording!.transcript!.segments.single.beginMs,
      BigInt.from(10),
    );
    expect(history.opened, isFalse);
    await switchOwner();
    turn.response.complete(
      const BridgeRecordingReply(answer: '晚到', citations: []),
    );
    await expectLater(result, throwsA(isA<AiException>()));
    expect(turn.released, isTrue);
  });
  test('课堂接收方变更不能借用旧授权，退出问答立即取消当前请求', () async {
    await expectLater(
      service.askRecording(question, expectedProfile: profile).single,
      throwsA(isA<AiException>()),
    );
    expect(requests, 0);
    final sub = service
        .askRecording(question, expectedProfile: selected)
        .listen((_) => fail('不应交付'));
    await turn.started.future;
    await sub.cancel();
    expect(turn.cancelled, isTrue);
    turn.response.complete(const BridgeRecordingReply(citations: []));
  });

  test('清除本机助手数据使用单次解绑清理，保留独立同步密钥', () async {
    final slot = SecureLocalAccountStore.aiSyncKey(
      (await accounts.read())!.account!.id,
    );
    await accounts.materials.write(slot, 'a' * 64);
    await service.clearLocalData();
    expect(history.clears, 0);
    expect(memories.localClears, 1);
    expect(await service.profiles(), isEmpty);
    expect(await accounts.materials.read(slot), 'a' * 64);
    expect(requests, 0);
  });

  for (final temporary in [true, false]) {
    test('同一聊天入口只有普通会话可请求个人记忆，读取前不打开记忆库：临时=$temporary', () async {
      final result = service
          .chat(
            '请按我的偏好安排',
            conversationId: temporary ? null : '对话',
            expectedProfile: selected,
            tools: testChatTools(),
          )
          .toList();
      await turn.started.future;
      expect(turn.access.memory, !temporary);
      expect(memoryKey, isNull);
      expect(turn.access.records, isTrue);
      expect(turn.access.school, isFalse);
      turn.replies.add(textReply('请补充日期。'));
      await turn.replies.close();
      expect(await result, ['请补充日期。']);
    });
  }
  test('展示后同一服务切到全部权限，不得按新权限发起日程操作', () async {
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
        fullAccess: true,
      ),
    );
    await expectLater(
      service.chat(
        '取消刚才',
        expectedProfile: selected,
        tools: AiTurnTools(
          onTask: (_) {},
          onCard: (_) {},
          agenda: AiAgendaTurn(
            session: Object(),
            number: 1,
            confirm: (_, _) async => true,
            onReceipt: (_, _) {},
          ),
        ),
      ),
      emitsError(isA<AiException>()),
    );
    expect(requests, 0);
  });
  test('无模型时打开记忆并清零临时密钥，不影响普通历史', () async {
    await service.delete(selected.id);
    await service.clearConversations();
    expect(memoryKey, isNull);
    final snapshot = await service.memories.read();
    expect(snapshot.enabled, isFalse);
    expect(snapshot.items.single.kind, AiMemoryKind.preference);
    expect(snapshot.items.single.text, '尽量简短');
    expect(memoryKey!, everyElement(0));
    expect(memories.released, isTrue);
    expect(requests, 0);
  });
  test('个人记忆开库失败也清零密钥，安全提示不外泄', () async {
    openFails = true;
    await expectLater(
      service.memories.read(),
      throwsA(
        isA<AiException>().having((e) => e.message, '提示', contains('个人记忆')),
      ),
    );
    expect(memoryKey!, everyElement(0));
    expect(requests, 0);
  });
  test('读取个人记忆中切换账号，不交付旧结果，释放句柄', () async {
    memories.pending = Completer<void>();
    final pending = service.memories.read();
    await memories.reading.future;
    expect(memoryKey!, everyElement(0));
    await switchOwner();
    memories.pending!.complete();
    await expectLater(pending, throwsA(isA<AiException>()));
    expect(memories.released, isTrue);
    memoryKey = null;
    await expectLater(service.memories.clear(), throwsA(isA<AiException>()));
    expect(memoryKey, isNull);
  });
  test('缓存密钥缺失不妨碍普通历史浏览，临时对话不读取记忆', () async {
    final account = (await accounts.read())!.account!;
    await accounts.cacheKey(account);
    await accounts.materials.delete('cache-key.${account.id}');
    history.created.add(selected.id);
    expect((await service.conversations()).single.title, '示例标题');
    final pending = service
        .chat('临时', expectedProfile: selected, tools: testChatTools())
        .toList();
    await turn.started.future;
    turn.replies.add(textReply());
    await turn.replies.close();
    await pending;
    expect(memoryKey, isNull);
    await expectLater(service.memories.read(), throwsA(isA<AiException>()));
    expect(memoryKey, isNull);
  });
  test('每轮模型请求在创建时就绑定读取密钥的账号代次', () async {
    final snapshot = (await accounts.capture())!;
    final pending = service
        .chat('示例', expectedProfile: selected, tools: testChatTools())
        .toList();
    await turn.started.future;
    turn.replies.add(textReply());
    await turn.replies.close();
    await pending;
    expect(captured?.generation, snapshot.state.generation);
    expect(captured?.account.id, snapshot.state.account!.id);
    await switchOwner();
    await expectLater(
      captured!.validate(),
      throwsA(isA<LocalAccountConflict>()),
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
            authorizedRevision: 42,
          )
          .drain<void>(),
      throwsA(isA<AiException>()),
    );
    expect(history.clears, 0);
    expect(history.authorized, isEmpty);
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
      SecureLocalAccountStore.aiProfilesKey(id),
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
    final scope = AccountSessionScope(
      generation: 1,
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
        .chat('提问', expectedProfile: selected, tools: testChatTools())
        .toList();
    await turn.started.future;
    await accounts.retain(account.username, retainSession: false);
    final binding = await accounts.bindSnapshot(
      (await accounts.capture())!,
      requireRestore: false,
    );
    scope.rebindAfterReauth(binding);
    expect(scope.assistant!.checkInput, same(service.checkInput));
    expect(turn.cancelled, isTrue);
    expect(await pending, isEmpty);
    expect(history.released, isTrue);
    await expectLater(
      service.draft('合成通知', expectedProfile: selected),
      throwsA(isA<AiException>()),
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
    expect(history.released, isTrue);
  });
  test('展示后切换服务，通知和续聊都不能授权或请求新接收方', () async {
    await service.save(profile, 'another-key');
    expect((await service.profiles()).first.id, isNot(selected.id));
    await expectLater(
      service.draft('通知', expectedProfile: selected),
      throwsA(isA<AiException>()),
    );
    await expectLater(
      service
          .chat(
            '问题',
            expectedProfile: selected,
            tools: testChatTools(),
            conversationId: '对话',
            authorizedRevision: 42,
          )
          .drain<void>(),
      throwsA(isA<AiException>()),
    );
    expect(history.authorized, isEmpty);
    expect(requests, 0);
  });
  test('同意续聊后授权和请求使用同一个目标 ID', () async {
    final answer = service
        .chat(
          '问题',
          expectedProfile: selected,
          tools: testChatTools(),
          conversationId: '对话',
          authorizedRevision: 42,
        )
        .toList();
    await turn.started.future;
    expect(history.authorized, [('对话', selected.id)]);
    expect(history.receivers, history.authorized);
    turn.replies.add(textReply());
    await turn.replies.close();
    await answer;
  });
  test('临时对话不打开历史库，退出页面后丢弃上下文', () async {
    final answer = service
        .chat('测试', expectedProfile: selected, tools: testChatTools())
        .toList();
    await turn.started.future;
    turn.replies.add(textReply('回答'));
    await turn.replies.close();
    expect(await answer, ['回答']);
    expect(turn.page.released, isFalse);
    service.resetTemporary();
    expect(turn.page.released, isTrue);
    expect(history.opened, isFalse);
  });
  test('编辑连接地址后，测试连接不能把旧密钥发送给新服务', () async {
    final old = (await service.profiles()).single;
    final changed = AiModelProfile(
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
        .chat('测试', expectedProfile: selected, tools: testChatTools())
        .toList();
    await turn.started.future;
    service.dispose();
    expect(turn.cancelled, isTrue);
    expect(await answer, isEmpty);
    expect(turn.released, isTrue);
    await expectLater(
      service.draft('通知', expectedProfile: selected),
      throwsA(isA<AiException>()),
    );
    expect(requests, 1);
  });
  test('用户停止等待时不必等模型返回下一段', () async {
    final sub = service
        .chat('提问', expectedProfile: selected, tools: testChatTools())
        .listen((_) {});
    await turn.started.future;
    await sub.cancel();
    expect(turn.cancelled, isTrue);
  });
  test('服务限流只在结束回执交付安全提示', () async {
    final events = <AiTaskEvent>[];
    final done = service
        .chat('提问', expectedProfile: selected, tools: testChatTools(events.add))
        .toList();
    await turn.started.future;
    turn.replies.add(
      const BridgeTaskEvent(
        kind: BridgeTaskEventKind.finished,
        phase: BridgeTaskPhase.finished,
        finished: BridgeTaskFinished(failure: BridgeAiFailure.rateLimited),
      ),
    );
    await turn.replies.close();
    expect(await done, isEmpty);
    expect((events.single as AiTaskFinished).message, contains('限流'));
    expect(turn.released, isTrue);
  });
  test('只向界面交付安全错误，不带服务异常原文', () async {
    final stream = service.chat(
      '提问',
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
    expect(turn.released, isTrue);
  });
}
