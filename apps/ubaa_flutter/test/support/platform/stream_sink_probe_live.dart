import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

part 'assistant_agenda_probe.dart';

void main() {
  _agendaProbe();
  const library = String.fromEnvironment('UBAA_PROBE_TEST_LIBRARY');

  setUpAll(() async {
    if (library.isEmpty || !File(library).existsSync()) {
      fail('请先构建 libubaa_flutter_bridge 动态库并传入 UBAA_PROBE_TEST_LIBRARY');
    }
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
  });

  Future<BridgeAiTurn> openTurn(Directory root) async {
    await File('${root.path}/materials.lock').create();
    await File('${root.path}/transaction.v1').writeAsString('UBAA1:C');
    await File('${root.path}/account-generation.v1').writeAsString('UBAA1:1');
    final scope = await BridgeSharedAccount.capture(
      directory: root.path,
      generation: BigInt.one,
      retainSession: false,
    );
    try {
      return await BridgeAiTurn.open(
        scope: scope,
        baseUrl: 'https://example.invalid',
        model: 'demo',
        apiKey: 'fixture',
      );
    } finally {
      scope.dispose();
    }
  }

  test('课堂资料为空时原生问答只交付缺失状态，不访问模型', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_empty_recording_');
    addTearDown(() => dir.delete(recursive: true));
    final turn = await openTurn(dir);
    addTearDown(turn.dispose);
    final reply = await turn.askRecording(
      request: const BridgeRecordingRequest(
        history: [],
        courseId: 'demo',
        subId: 'fixture',
        resourceGuid: 'recording',
        task: BridgeRecordingTask.question,
        prompt: '数组是什么？',
      ),
    );
    expect(reply.answer, isNull);
    expect(reply.citations, isEmpty);
    expect(reply.coverage, isNotNull);
  });

  test('合成账号经 App 和原生绑定管理记忆，清历史保留记忆，清账号删除数据库', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_memory_account_');
    addTearDown(() => dir.delete(recursive: true));
    final client = await BridgeClient.open(configDir: dir.path);
    try {
      expect(client.contractVersion(), supportedBridgeContractVersion);
    } finally {
      await client.dispose();
    }
    final accounts = await savedAccounts();
    final id = (await accounts.read())!.account!.id;
    final db = File('${dir.path}/ai/$id.sqlite');
    final session = AppSession(
      configDir: dir.path,
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.setAssistantEnabled(true);
    final assistant = session.assistant!;
    expect(await assistant.profiles(), isEmpty);
    expect(await db.exists(), isFalse);
    final memories = assistant.memories;
    expect((await memories.read()).enabled, isFalse);
    await memories.setEnabled(true);
    await assistant.clearConversations();
    expect((await memories.read()).enabled, isTrue);
    expect(await db.exists(), isTrue);
    expect((await assistant.sync.state()).enabled, isFalse);
    await assistant.clearLocalData();
    expect((await memories.read()).enabled, isFalse);
    expect((await assistant.sync.state()).hasKey, isFalse);
    await memories.setEnabled(true);
    await session.setAssistantEnabled(false);
    await session.clearAssistantLocalData();
    expect(session.assistant, isNull);
    await session.setAssistantEnabled(true);
    expect((await session.assistant!.memories.read()).enabled, isFalse);
    await session.logout(clearAccount: true);
    expect(await db.exists(), isFalse);
    await expectLater(memories.read(), throwsException);
    expect(await db.exists(), isFalse);
  });

  test('原生个人记忆默认关闭，关闭后保留，错误密钥或其他进程撤销时不能覆盖', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_memory_');
    addTearDown(() => dir.delete(recursive: true));
    await File('${dir.path}/materials.lock').create();
    await File('${dir.path}/transaction.v1').writeAsString('UBAA1:C');
    final generation = File('${dir.path}/account-generation.v1');
    await generation.writeAsString('UBAA1:1');
    final scope = await BridgeSharedAccount.capture(
      directory: dir.path,
      generation: BigInt.one,
      retainSession: false,
    );
    addTearDown(scope.dispose);
    final history = await BridgeAiHistory.open(
      configDir: dir.path,
      accountId: '0123456789abcdef0123456789abcdef',
    );
    addTearDown(history.dispose);
    Future<BridgeAiMemories> open(int value) async {
      final key = Uint8List(32)..fillRange(0, 32, value);
      try {
        return await BridgeAiMemories.open(
          scope: scope,
          history: history,
          accountKey: key,
        );
      } finally {
        key.fillRange(0, 32, 0);
      }
    }

    final store = await open(5);
    addTearDown(store.dispose);
    expect((await store.snapshot()).enabled, isFalse);
    Future<void> save([String? id]) => store.save(
      id: id,
      kind: BridgeAiMemoryKind.goal,
      topic: '合成主题',
      text: id == null ? '示例' : '修改',
    );
    await expectLater(save(), throwsA(isA<BridgeAiError>()));
    await store.setEnabled(enabled: true);
    await save();
    final row = (await store.snapshot()).items.single;
    expect(row.kind, BridgeAiMemoryKind.goal);
    expect(row.inferred, isFalse);
    await save(row.id);
    await history.clear();
    await store.setEnabled(enabled: false);
    await expectLater(open(6), throwsA(isA<BridgeAiError>()));
    final reopened = await open(5);
    addTearDown(reopened.dispose);
    final result = await reopened.snapshot();
    expect(result.enabled, isFalse);
    expect(result.items.single.text, '修改');
    await reopened.delete(id: row.id);
    expect((await store.snapshot()).items, isEmpty);
    await store.setEnabled(enabled: true);
    await save();
    final sync = await BridgeAiSync.open(
      memories: store,
      accountId: '0123456789abcdef0123456789abcdef',
      owner: 'synthetic',
    );
    addTearDown(sync.dispose);
    await expectLater(
      sync.enable(),
      throwsA(
        isA<BridgeAiSyncError>().having(
          (e) => e.failure,
          '未核实云端',
          BridgeAiSyncFailure.disabled,
        ),
      ),
    );
    await store.clearLocalData();
    expect(await history.syncEnabled(), isFalse);
    expect((await reopened.snapshot()).items, isEmpty);
    expect((await reopened.snapshot()).enabled, isFalse);
    await store.setEnabled(enabled: true);
    await save();
    await generation.writeAsString('UBAA1:2');
    await expectLater(store.clearLocalData(), throwsA(isA<BridgeAiError>()));
    await expectLater(store.clear(), throwsA(isA<BridgeAiError>()));
    await expectLater(reopened.snapshot(), throwsA(isA<BridgeAiError>()));
    await expectLater(open(5), throwsA(isA<BridgeAiError>()));
  });

  test('合成账号可绑定日程和记忆，首段前撤销不调用刷新与确认', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_tools_');
    addTearDown(() => dir.delete(recursive: true));
    final turn = await openTurn(dir);
    addTearDown(turn.dispose);
    final scope = await BridgeSharedAccount.capture(
      directory: dir.path,
      generation: BigInt.one,
      retainSession: false,
    );
    const id = '0123456789abcdef0123456789abcdef';
    final client = LiveBridgeSessionClient(
      await BridgeClient.open(configDir: dir.path),
      configDir: dir.path,
      accountId: id,
    );
    addTearDown(client.dispose);
    await client.bindSharedAccount(scope);
    await client.agendaBackend.openAccount(id);
    Future<void> bind(String owner) => client.bindAssistantCampus(
      turn: turn,
      owner: owner,
      input: BridgeAiCampusInput(
        term: '',
        weeks: [],
        scheduleTtlSeconds: CoreSlotId.scheduleWeek.staleTime.inSeconds,
        examTtlSeconds: const ExamArrangementKey('').staleTime.inSeconds,
        spocTtlSeconds: CoreSlotId.spocAssignments.staleTime.inSeconds,
        judgeTtlSeconds: CoreSlotId.judgeSummaries.staleTime.inSeconds,
      ),
      refresh: (_) => fail('取消时不刷新'),
    );
    await expectLater(bind('其他账号'), throwsA(isA<AiException>()));
    await bind(id);
    final history = await BridgeAiHistory.open(
      configDir: dir.path,
      accountId: id,
    );
    addTearDown(history.dispose);
    final memory = await BridgeAiMemories.open(
      scope: scope,
      history: history,
      accountKey: Uint8List(32),
    );
    addTearDown(memory.dispose);
    await memory.setEnabled(enabled: true);
    await turn.bindMemories(memories: memory, decide: (_) => fail('取消时不确认'));
    final chat = await history.create(service: 'a', title: '合成');
    final page = history.conversation(service: 'a', id: chat);
    addTearDown(page.dispose);
    turn.cancel();
    final result = await turn.chat(prompt: '我的记忆', conversation: page).single;
    expect(result.failure, BridgeAiFailure.cancelled);
    expect(result.card, isNull);
    expect(await history.list(), isEmpty);
  });

  test('原生资料回调绑定本轮账号，临时对话取消不读取，撤销后拒绝再次绑定', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_record_');
    addTearDown(() => dir.delete(recursive: true));
    final turn = await openTurn(dir);
    addTearDown(turn.dispose);
    Future<void> bind() =>
        turn.bindRecord(selected: false, read: (_) => fail('不应读取本机资料'));
    await bind();
    turn.cancel();
    final page = BridgeAiConversation.temporary();
    addTearDown(page.dispose);
    final result = await turn
        .chat(prompt: '我还借了哪些书', conversation: page)
        .single;
    expect(result.failure, BridgeAiFailure.cancelled);
    await File('${dir.path}/account-generation.v1').writeAsString('UBAA1:2');
    await expectLater(bind(), throwsA(isA<BridgeAiError>()));
  });

  test('原生业务提议在取消和账号撤销后均不发出模型请求', () async {
    for (final cancel in [true, false]) {
      final dir = await Directory.systemTemp.createTemp('ubaa_ai_business_');
      addTearDown(() => dir.delete(recursive: true));
      final turn = await openTurn(dir);
      addTearDown(turn.dispose);
      if (cancel) {
        turn.cancel();
      } else {
        await File('${dir.path}/account-generation.v1')
            .writeAsString('UBAA1:2');
      }
      await expectLater(
        turn.bindBusiness(prompt: '帮我办理续借'),
        throwsA(
          isA<BridgeAiError>().having(
            (e) => e.failure,
            '状态',
            BridgeAiFailure.cancelled,
          ),
        ),
      );
    }
  });

  test('已取消的模型请求通过订阅交付终态，不产生未处理异步异常', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_ai_cancel_');
    addTearDown(() => dir.delete(recursive: true));
    final turn = await openTurn(dir);
    addTearDown(turn.dispose);
    turn.cancel();
    final page = BridgeAiConversation.temporary();
    addTearDown(page.dispose);
    final chunk = await turn.chat(prompt: '取消', conversation: page).single;
    expect(chunk.failure, BridgeAiFailure.cancelled);
    expect(chunk.text, isEmpty);
  });

  test('原生历史绑定创建时的代次，外部撤销后不发请求、不保存首轮标题', () async {
    final dir = await Directory.systemTemp.createTemp('ubaa_ai_probe_');
    addTearDown(() => dir.delete(recursive: true));
    Future<BridgeAiHistory> open() => BridgeAiHistory.open(
      configDir: dir.path,
      accountId: '1234567890abcdef1234567890abcdef',
    );
    final history = await open();
    final id = await history.create(service: 'a', title: '示例');
    await history.rename(id: id, title: '新标题');
    expect(await history.list(), isEmpty);
    final draft = await history.messages(id: id);
    expect(draft.messages, isEmpty);
    await expectLater(
      history.authorize(id: id, service: 'b', revision: draft.revision),
      throwsA(isA<BridgeAiError>()),
    );
    final turn = await openTurn(dir);
    // 模拟其他进程在创建句柄后撤销账号，不调用本进程的 cancel。
    await File('${dir.path}/account-generation.v1').writeAsString('UBAA1:2');
    final page = history.conversation(service: 'a', id: id);
    final result = await turn.chat(prompt: '取消', conversation: page).single;
    expect(result.failure, BridgeAiFailure.cancelled);
    page.dispose();
    turn.dispose();
    expect(await history.list(), isEmpty);
    await history.delete(id: id);
    await expectLater(history.messages(id: id), throwsA(isA<BridgeAiError>()));
    history.dispose();
    final resumed = await open();
    addTearDown(resumed.dispose);
    expect(await resumed.list(), isEmpty);
    await resumed.clear();
  });

  test('真实 FRB 2.13.0 BridgeClient.subscribeEvents 支持订阅、取消与重订阅清理', () async {
    expect(bridgeHello(), 'UBAA FRB 2.13.0 ready');
    final tempDir = await Directory.systemTemp.createTemp(
      'ubaa_frb_sink_probe_',
    );
    BridgeClient? client;
    try {
      client = await BridgeClient.open(configDir: tempDir.path);
      final events1 = <BridgeEvent>[];
      final sub1 = client.subscribeEvents().listen(events1.add);
      client.onNetworkChanged(online: false);

      final events2 = <BridgeEvent>[];
      final sub2 = client.subscribeEvents().listen(events2.add);

      // 两个订阅由原生任务异步注册。等重订阅关闭其中一个流，再验证销毁会关闭剩余流。
      final closed = [sub1.asFuture<void>(), sub2.asFuture<void>()];
      await Future.any(closed);
      await client.dispose();
      await Future.wait(closed);
      await sub1.cancel();
      await sub2.cancel();
      client = null;
    } finally {
      await client?.dispose();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    }
  });
}
