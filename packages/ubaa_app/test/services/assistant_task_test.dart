import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/src/bridge/live_bridge_adapter.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/ubaa_app.dart' show AccountSessionScope, ResourceStore;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/fake_bridge.dart'
    show FakeBridgeSessionClient;
import 'package:ubaa_test_support/recovery.dart';

import 'assistant_task_fixture.dart';
import 'assistant_storage_fakes.dart';
import 'task_business_fixture.dart' show FixtureApi;
import 'business_fixture.dart' show LoanWrites;

void main() {
  late SecureLocalAccountStore accounts;
  late AiProfileStore profiles;
  late AccountAssistant service;
  late AiModelProfile selected;
  late FakeTaskTurn turn, next;
  late LoanWrites writes;
  late FixtureApi api;
  late FakeAiHistory history;

  late List<AiTaskEvent> events;
  late List<BridgeAiProviderOptions> connections;
  setUp(() async {
    accounts = await savedAccounts() as SecureLocalAccountStore;
    profiles = AiProfileStore.fromSnapshot(
      accounts,
      (await accounts.capture())!,
    );
    events = [];
    connections = [];
    turn = FakeTaskTurn();
    writes = LoanWrites();
    api = FixtureApi();
    history = FakeAiHistory();
    next = FakeTaskTurn();
    service = AccountAssistant(
      profiles,
      configDir: '/fixture',
      checkInput: ({required text}) => false,
      temporary: FakeAiPage.new,
      openHistory: ({required configDir, required accountId}) async => history,
      business: AssistantBusiness(
        LiveBridgeSessionClient(
          api,
          configDir: '/fixture',
          accountId: profiles.accountId,
        ),
        writes,
        ihome: () => null,
        report: (_) => fail('不应发起业务写入'),
      ),
      open:
          ({
            required binding,
            required baseUrl,
            required model,
            required apiKey,
            required options,
          }) async {
            connections.add(options);
            return connections.length == 1 ? turn : next;
          },
    );
    addTearDown(service.dispose);
    await service.save(
      AiModelProfile(
        id: '',
        name: '合成服务',
        baseUrl: 'https://api.deepseek.com/v1',
        model: 'deepseek-flash',
        fullAccess: true,
        campusAccess: true,
        dialect: AiDialect.deepSeek,
        permissions: AiProfilePermissions(automatic: true),
        probe: const (
          streaming: false,
          tools: true,
          nonStreaming: true,
          structuredOutput: null,
        ),
      ),
      'fixture',
    );
    selected = (await service.profiles()).single;
  });
  Stream<String> chat({
    void Function(AiTaskEvent)? respond,
    bool readOnly = false,
  }) => service.chat(
    '合成任务',
    expectedProfile: selected,
    tools: AiTurnTools(
      onCard: (_) => fail('不应进入旧路径'),
      readOnly: readOnly,
      onBusiness: () => fail('无需打开表单'),
      feedback: AiTurnFeedback(
        onTask: (event) {
          events.add(event);
          respond?.call(event);
        },
      ),
    ),
  );

  test('原票依次允许、选择、拒绝确认。纯卡和用量有效，历史失败不再发起', () async {
    turn.segments.addAll([
      [taskNeed(BridgeTaskNeedKind.permission, 1)],
      [taskCards, taskNeed(BridgeTaskNeedKind.selection, 2)],
      [taskNeed(BridgeTaskNeedKind.confirmation, 3)],
      [
        const BridgeTaskEvent(
          kind: BridgeTaskEventKind.usage,
          phase: BridgeTaskPhase.finished,
          usage: BridgeTaskUsage(requests: 2, tools: 3),
        ),
        taskFinished,
      ],
    ]);
    final result = await chat(
      respond: (e) {
        if (e is AiTaskPermission) {
          e.respond(AiTaskPermissionChoice.once);
          e.respond(AiTaskPermissionChoice.always);
        }
        if (e is AiTaskSelection) {
          e.respond('旧引用');
          e.respond('b');
        }
        if (e is AiTaskConfirmation) {
          e.respond(false);
          e.respond(true);
        }
      },
    ).toList();
    expect(result, isEmpty);
    expect(turn.entries, [BridgeTaskEntry.chat]);
    expect(turn.prompts, isEmpty);
    expect(connections.single.dialect, BridgeAiDialect.deepSeek);
    expect(connections.single.nonStreaming, isTrue);
    expect(turn.accessLog.every((a) => a.automatic), isTrue);
    expect(
      events.whereType<AiTaskDelivery>().single.cards.single.resolvedRoute,
      ConnectionMode.direct,
    );
    expect(turn.tickets, [1, 2, 3]);
    expect(turn.repliesSent.map((r) => r.accepted), [true, null, false]);
    expect(turn.repliesSent[1].reference, 'b');
    expect(turn.accessLog.every((a) => a.categories.isEmpty), isTrue);
    expect(
      (await service.profiles()).single.allows(AiDataCategory.loans),
      isFalse,
    );
    expect(
      events.whereType<AiTaskDelivery>().single.cards.single.rows.single.title,
      '合成图书',
    );
    expect(events.whereType<AiTaskUsage>().single.inputTokens, isNull);
    expect((events.last as AiTaskFinished).historySaved, isFalse);
    expect(turn.released, isTrue);
  });

  test('持续授权只保存当前类别，用原票继续已开始的任务', () async {
    turn.segments.addAll([
      [taskCards, taskNeed(BridgeTaskNeedKind.permission, 1)],
      [taskNeed(BridgeTaskNeedKind.selection, 2)],
      [taskFinished],
    ]);
    await chat(
      respond: (e) {
        if (e is AiTaskPermission) e.respond(AiTaskPermissionChoice.always);
        if (e is AiTaskSelection) e.respond('b');
      },
    ).drain<void>();
    final latest = (await service.profiles()).single;
    expect(latest.permissions!.categories, {AiDataCategory.loans});
    expect(latest.automatic, isTrue);
    expect(
      events.whereType<AiTaskPermissionSaved>().single.category,
      AiDataCategory.loans,
    );
    expect(events.whereType<AiTaskDelivery>(), hasLength(1));
    expect(events.last, isA<AiTaskFinished>());
    expect(turn.tickets, [1, 2]);
    expect(turn.repliesSent.first.kind, BridgeTaskReplyKind.permissionSaved);
    expect(turn.accessLog.every((a) => a.categories.isEmpty), isTrue);
    expect(turn.entries, hasLength(1));
    expect(connections, hasLength(1));
    expect(turn.cancelled, isFalse);
    expect(writes.sent, isEmpty);
  });

  test('旧档全权仅按本次选择增补借阅，下一轮已授权不再打扰', () async {
    await service.save(
      AiModelProfile(
        id: '',
        name: '旧服务',
        baseUrl: selected.baseUrl,
        model: selected.model,
        fullAccess: true,
      ),
      'fixture',
    );
    selected = (await service.profiles()).first;
    expect(selected.permissions, isNull);
    turn.segments.addAll([
      [taskNeed(BridgeTaskNeedKind.permission, 1)],
      [taskFinished],
    ]);
    await chat(
      respond: (e) {
        if (e is AiTaskPermission) e.respond(AiTaskPermissionChoice.always);
      },
    ).drain<void>();
    selected = (await service.profiles()).first;
    expect(selected.automatic, isFalse);
    expect(selected.permissions!.categories, {AiDataCategory.loans});
    expect(turn.tickets, [1]);
    expect(turn.accessLog.any((a) => a.automatic), isFalse);
    next.segments.addAll([
      [taskNeed(BridgeTaskNeedKind.permission, 1)],
      [taskCards, taskFinished],
    ]);
    await chat(
      respond: (e) {
        if (e is AiTaskPermission) e.respond(AiTaskPermissionChoice.deny);
      },
    ).drain<void>();
    expect(events.whereType<AiTaskPermission>(), hasLength(1));
    expect(next.accessLog.first.categories, [BridgeTaskCategory.loans]);
    expect(next.repliesSent.single.kind, BridgeTaskReplyKind.permissionSaved);
    expect(next.accessLog.any((a) => a.automatic), isFalse);
  });

  test('持续授权后外部撤销，后续票据不能恢复，也不补写已撤销的授权', () async {
    turn.segments.addAll([
      [taskNeed(BridgeTaskNeedKind.permission, 1)],
      [taskNeed(BridgeTaskNeedKind.selection, 2)],
      [taskFinished],
    ]);
    final result = chat(
      respond: (e) {
        if (e is AiTaskPermission) e.respond(AiTaskPermissionChoice.always);
        if (e is AiTaskSelection) {
          unawaited(
            profiles
                .save(
                  AiProfile(
                    id: selected.id,
                    name: selected.name,
                    baseUrl: selected.baseUrl,
                    model: selected.model,
                    apiKey: '',
                    dialect: selected.dialect,
                    fullAccess: true,
                    permissions: selected.permissions,
                  ),
                )
                .then((_) => e.respond('b')),
          );
        }
      },
    ).drain<void>();
    await expectLater(result, throwsA(isA<AiException>()));
    expect(turn.tickets, [1]);
    expect(
      (await service.profiles()).single.allows(AiDataCategory.loans),
      isFalse,
    );
    expect(writes.sent, isEmpty);
  });

  test('同账号同地址更换模型后，旧卡片不能恢复或扩权', () async {
    turn.segments.add([taskNeed(BridgeTaskNeedKind.permission, 1)]);
    final pending = Completer<AiTaskPermission>();
    final result = chat(
      respond: (e) {
        if (e is AiTaskPermission) pending.complete(e);
      },
    ).toList();
    final permission = await pending.future;
    await profiles.save(
      AiProfile(
        id: selected.id,
        name: selected.name,
        baseUrl: selected.baseUrl,
        model: 'other',
        apiKey: '',
        dialect: selected.dialect,
        permissions: selected.permissions,
      ),
    );
    permission.respond(AiTaskPermissionChoice.always);
    await expectLater(result, throwsA(isA<AiException>()));
    expect(turn.tickets, isEmpty);
    expect((await service.profiles()).single.model, 'other');
    expect(
      (await service.profiles()).single.allows(AiDataCategory.loans),
      isFalse,
    );
  });

  test('同号同模型仅更换密钥时，旧授权卡不能给新连接保存许可', () async {
    await service.save(
      const AiModelProfile(
        id: '',
        name: '新服务',
        baseUrl: 'https://example.invalid',
        model: 'demo',
      ),
      'fixture-key',
    );
    selected = (await service.profiles()).first;
    turn.segments.add([taskNeed(BridgeTaskNeedKind.permission, 1)]);
    final pending = Completer<AiTaskPermission>();
    final result = chat(
      respond: (e) {
        if (e is AiTaskPermission) pending.complete(e);
      },
    ).toList();
    final permission = await pending.future;
    await profiles.save(
      AiProfile(
        id: selected.id,
        name: selected.name,
        baseUrl: selected.baseUrl,
        model: selected.model,
        apiKey: 'fixture-new',
      ),
    );
    permission.respond(AiTaskPermissionChoice.always);
    await expectLater(result, throwsA(isA<AiException>()));
    expect(turn.tickets, isEmpty);
    expect((await service.profiles()).first.permissions, isNull);
  });

  test('新消息直接替换等待中的卡片，迟到的同意不再恢复', () async {
    turn.segments.add([taskNeed(BridgeTaskNeedKind.permission, 1)]);
    next.segments.add([taskCards, taskFinished]);
    final pending = Completer<AiTaskPermission>();
    final old = chat(
      respond: (e) {
        if (e is AiTaskPermission) pending.complete(e);
      },
    ).toList();
    final permission = await pending.future;
    await chat(readOnly: true).drain<void>();
    permission.respond(AiTaskPermissionChoice.once);
    expect(await old, isEmpty);
    expect(turn.cancelled, isTrue);
    expect(turn.tickets, isEmpty);
    expect(next.entries.single, BridgeTaskEntry.readOnly);
    expect(
      next.accessLog.single.school ||
          next.accessLog.single.agenda ||
          next.accessLog.single.automatic,
      isFalse,
    );
  });

  test('任务内重复票不再执行宿主动作，保留已交付的回执', () async {
    turn.segments.addAll([
      [taskNeed(BridgeTaskNeedKind.permission, 1)],
      [
        const BridgeTaskEvent(
          kind: BridgeTaskEventKind.receipt,
          phase: BridgeTaskPhase.checking,
          receipt: BridgeTaskReceipt(
            index: 0,
            kind: BridgeTaskActionKind.reserve,
            status: BridgeTaskWriteStatus.possiblySent,
            orderId: 42,
            resolvedRoute: BridgeConnectionMode.webVpn,
          ),
        ),
        taskNeed(BridgeTaskNeedKind.submit, 1),
      ],
    ]);
    await expectLater(
      chat(
        respond: (e) {
          if (e is AiTaskPermission) e.respond(AiTaskPermissionChoice.once);
        },
      ).drain<void>(),
      throwsA(isA<AiException>()),
    );
    expect(turn.tickets, [1]);
    final receipt = events.whereType<AiTaskReceipt>().single;
    expect(receipt.orderId, 42);
    expect(receipt.resolvedRoute, ConnectionMode.webvpn);
    expect(receipt.blocksReplay, isTrue);
    expect(events.whereType<AiTaskFinished>(), isEmpty);
  });

  test('历史可单独打开，保留卡片快照和修订号，不恢复原引用或权限', () async {
    await service.delete(selected.id);
    history.preview = const BridgeAiPreview(
      revision: 17,
      messages: [
        BridgeAiMessage(text: '旧问答', fromUser: true, cards: []),
        BridgeAiMessage(
          text: '',
          fromUser: false,
          cards: [
            BridgeAiHistoryCard(
              kind: BridgeAiHistoryCardKind.loans,
              fetchedAtMs: 100,
              coverage: BridgeTaskCoverage.partial,
              refreshable: true,
              linked: false,
              rows: [
                BridgeTaskRow(
                  title: '合成图书',
                  reference: '旧引用',
                  notArranged: false,
                ),
              ],
            ),
          ],
        ),
      ],
    );
    final page = await service.messages('合成对话');
    expect(page.revision, 17);
    expect(page.messages.first.cards, isEmpty);
    final card = page.messages.last.cards.single;
    expect(card.fetchedAtMs, 100);
    expect(card.coverage, AiTaskCoverage.partial);
    expect(card.rows.single.reference, isNull);
    expect(connections, isEmpty);
  });

  const identity = (conversationId: '历史', revision: 5, turn: 1, card: 0);
  Future<AiTaskCard> refresh() async {
    await service.save(
      selected.copyWith(
        permissions: AiProfilePermissions(
          categories: [AiDataCategory.loans, AiDataCategory.calendar],
          automatic: true,
        ),
      ),
      null,
    );
    selected = (await service.profiles()).single;
    return service.refreshHistoryCard(identity, expectedProfile: selected);
  }

  test('按原条件只读更新借阅，不进入模型、旧工具或办理链路', () async {
    history.preview = const BridgeAiPreview(revision: 5, messages: []);
    final card = await refresh();
    expect(card.rows.single.title, '合成书目');
    expect(card.rows.single.reference, isNull);
    expect(card.fetchedAtMs, isNotNull);
    expect(
      turn.keys.single,
      const BridgeAiHistoryCardKey(revision: 5, turn: 1, card: 0),
    );
    expect(turn.calendars, 0);
    expect(turn.entries, isEmpty);
    expect(turn.prompts, isEmpty);
    expect(api.sent, isEmpty);
    expect(writes.sent, isEmpty);
    expect(turn.released, isTrue);
  });
  test('刷新日历只调用一次专门入口，保留获取时间，禁止沿用任何引用或写权限', () async {
    turn.query = BridgeTaskReadKind.exams;
    history.preview = const BridgeAiPreview(revision: 5, messages: []);
    final card = await refresh();
    expect(card.fetchedAtMs, 456);
    expect(card.rows.single.reference, isNull);
    expect(turn.calendars, 1);
    expect(turn.keys.last, turn.keys.first);
    expect(
      turn.accessLog.every((a) => !a.automatic && !a.school && !a.agenda),
      isTrue,
    );
    expect(turn.entries, isEmpty);
    expect(turn.prompts, isEmpty);
  });
  test('忙闲卡缺本机日程和场地权限，不传给日历执行', () async {
    turn.query = BridgeTaskReadKind.free;
    await expectLater(refresh(), throwsA(isA<AiException>()));
    expect(turn.calendars, 0);
    expect(turn.entries, isEmpty);
  });
  test('刷新返回前历史修订已改变，旧卡不交付', () async {
    history.preview = const BridgeAiPreview(revision: 6, messages: []);
    await expectLater(
      refresh(),
      throwsA(
        isA<AiException>().having((e) => e.message, '提示', contains('对话已变化')),
      ),
    );
    expect(writes.sent, isEmpty);
  });
  test('旧日程关联不能代替当前日程权限', () async {
    await expectLater(
      service.recheckHistoryItem(identity, expectedProfile: selected),
      throwsA(
        isA<AiException>().having((e) => e.message, '提示', contains('未获准')),
      ),
    );
    expect(turn.entries, isEmpty);
    expect(turn.released, isTrue);
  });

  test('纯日历也只在原票读取、恢复一次，不把日历值伪装成宿主行', () async {
    turn.segments.addAll([
      [taskNeed(BridgeTaskNeedKind.reads, 1)],
      [taskFinished],
    ]);
    await chat(readOnly: true).drain<void>();
    expect(turn.calendarTickets, [1]);
    expect(turn.tickets, [1]);
    expect(turn.repliesSent.single.kind, BridgeTaskReplyKind.reads);
    expect(turn.repliesSent.single.reads, isEmpty);
    expect(writes.sent, isEmpty);
  });

  test('不支持的组合不回退聊天或第二次路由', () async {
    turn.route = BridgeTaskRoute.unsupported;
    await expectLater(chat().drain<void>(), throwsA(isA<AiException>()));
    expect(turn.entries, [BridgeTaskEntry.chat]);
    expect(turn.prompts, isEmpty);
    expect(turn.accessLog, isEmpty);
  });

  test('撤销工具能力后不能沿用先前的免确认执行许可', () async {
    turn.segments.add([taskNeed(BridgeTaskNeedKind.permission, 1)]);
    final pending = Completer<AiTaskPermission>();
    final result = chat(
      respond: (e) {
        if (e is AiTaskPermission) pending.complete(e);
      },
    ).toList();
    final permission = await pending.future;
    await profiles.recordProbe((await profiles.load()).single, (
      streaming: true,
      tools: false,
      nonStreaming: false,
      structuredOutput: null,
    ));
    permission.respond(AiTaskPermissionChoice.once);
    await expectLater(result, throwsA(isA<AiException>()));
    expect(turn.tickets, isEmpty);
    expect(writes.sent, isEmpty);
  });

  test('同绑定认证取消只回拒绝，旧回调不能再次放行', () async {
    turn.segments.addAll([
      [taskNeed(BridgeTaskNeedKind.authentication, 1)],
      [taskFinished],
    ]);
    await chat(
      respond: (e) {
        if (e is AiTaskAuthentication) {
          e.cancel();
          service.completeTaskAuthentication(e, service);
        }
      },
    ).drain<void>();
    expect(turn.repliesSent.single.kind, BridgeTaskReplyKind.authenticated);
    expect(turn.repliesSent.single.accepted, isFalse);
    expect(next.previous, isNull);
  });

  for (final requested in [false, true]) {
    test('同号换代只移交本轮主动认证：$requested', () async {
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
        accounts: accounts,
      );
      addTearDown(scope.dispose);
      turn.segments.add([taskNeed(BridgeTaskNeedKind.authentication, 1)]);
      next.segments.add([taskFinished]);
      final pending = Completer<AiTaskAuthentication>();
      final result = chat(
        respond: (e) {
          if (e is AiTaskAuthentication) pending.complete(e);
        },
      ).toList();
      final request = await pending.future;
      await accounts.retain(account.username, retainSession: false);
      final binding = await accounts.bindSnapshot(
        (await accounts.capture())!,
        requireRestore: false,
      );
      scope.rebindAfterReauth(binding, task: requested ? request : null);
      expect(request.continuesWith(scope.assistant!), requested);
      expect(await result, isEmpty);
      expect(next.previous, requested ? same(turn) : isNull);
      expect(next.entries, isEmpty);
      if (requested) {
        expect(connections.last, connections.first);
        expect(
          next.accessLog.single.generation,
          BigInt.from(binding.generation),
        );
        expect(next.accessLog.single.automatic, isTrue);
        expect(next.accessLog.single.service, selected.id);
        expect(next.accessLog.single.account, account.id);
        expect(scope.assistant!.models, same(service.models));
      }
      expect(next.tickets, requested ? [1] : isEmpty);
      expect(turn.tickets, isEmpty);
      expect(turn.released, isTrue);
      expect(turn.cancelled, !requested);
    });
  }
}
