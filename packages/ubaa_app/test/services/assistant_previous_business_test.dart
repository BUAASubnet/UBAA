import 'dart:async';

import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import 'assistant_storage_fakes.dart';
import 'assistant_agenda_fakes.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/src/services/records/intent.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import 'business_fixture.dart';

void main() {
  var now = DateTime(2026, 12, 13);
  late FakeBridgeSessionClient client;
  late HandoffWrites writes;
  late ResourceStore store;
  late AssistantRecords reader;
  late AssistantBusiness service;
  late RecordWindow window;
  late RecordTurn turn;
  final session = Object();
  var active = true;
  var confirms = 0;
  late void Function() after;
  final loans = const [
    LibraryLoan(id: 'a', title: '算法', canRenewTimes: 1),
    LibraryLoan(id: 'b', title: '算法', canRenewTimes: 2),
  ];
  setUp(() {
    active = true;
    confirms = 0;
    after = () {};
    client = FakeBridgeSessionClient();
    writes = HandoffWrites();
    store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    reader = AssistantRecords(store, client);
    service = AssistantBusiness(
      client,
      writes,
      ihome: () => null,
      report: (_) {},
    );
    window = RecordWindow();
    turn = window.begin(session);
    client.remoteDynamicData[const LibraryLoansKey()] = loans;
  });
  Future<AiToolCard> read(BridgeRecordTopic kind) async {
    final cards = <AiToolCard>[];
    await reader.request(
      BridgeRecordQuery(
        topic: kind,
        evidence: const BridgeRecordSpan(start: 0, end: 2),
      ),
      selected: null,
      prompt: '列表',
      owner: '甲',
      valid: () async => active,
      deliver: cards.add,
      turn: turn,
    );
    return cards.single;
  }

  Future<String> run(
    BridgeAiBusiness operation, {
    String term = '第二项',
    String field = 'previousRow',
    bool full = false,
    String? prompt,
    Object? key,
    RecordTurn? previous,
  }) => service.runVerified(
    BridgeAiBusinessDecision(
      allowChoice: false,
      preferred: const [],
      fields: [field],
      plan: BridgeAiBusinessPlan(
        operation: operation,
        terms: [term],
        exclude: const [],
      ),
    ),
    AiBusinessInteraction(
      choose: (_) async => fail('不能重新选择其它目标'),
      confirm: (_, _) async {
        confirms++;
        after();
        return true;
      },
    ),
    sources: BusinessSources(
      previous: previous ?? window.begin(key ?? session),
      resources: store,
    ),
    prompt: prompt ?? '请办理$term',
    fullAccess: full,
    current: () async => active,
  );

  test('最后一本按展示顺序从末尾计数，不能误续借第一本', () async {
    await read(BridgeRecordTopic.loans);
    await run(
      BridgeAiBusiness.loanRenew,
      prompt: '给我续借最后一本',
      term: '最后一本',
      full: true,
    );
    expect((writes.sent.single as LibraryLoanRenewRequest).loanId, 'b');
  });
  test('明确卡片序号才可在多张清单里定位，位置和办理动作均须对应', () async {
    await read(BridgeRecordTopic.loans);
    await read(BridgeRecordTopic.loans);
    await service.runVerified(
      const BridgeAiBusinessDecision(
        allowChoice: false,
        preferred: [],
        fields: ['previousCard', 'previousRow'],
        plan: BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.loanRenew,
          terms: ['第2张', '第一本'],
          exclude: [],
        ),
      ),
      AiBusinessInteraction(
        choose: (_) async => fail('不需要重新选'),
        confirm: (_, _) async => true,
      ),
      sources: BusinessSources(previous: window.begin(session)),
      prompt: '请把第2张里的第一本续借',
      fullAccess: true,
      current: () async => true,
    );
    expect((writes.sent.single as LibraryLoanRenewRequest).loanId, 'a');
  });
  test('缺少签到点的已选课可展示，后续恢复也不能从这张卡片发起签退', () async {
    client.remoteCoreData[CoreSlotId.bykcChosen] = signPage(
      BykcSignKind.signOut,
      hasPoint: false,
    );
    final card = await read(BridgeRecordTopic.boyaChosen);
    expect(card.rows, hasLength(1));
    client.remoteCoreData[CoreSlotId.bykcChosen] = signPage(
      BykcSignKind.signOut,
    );
    final reply = await run(
      BridgeAiBusiness.bykcSignOut,
      term: '这门',
      field: 'previous',
      prompt: '帮我签退这门',
      full: true,
    );
    expect(reply, contains('上一轮卡片'));
    expect(writes.sent, isEmpty);
  });
  test('从已选课卡片签退须在确认后仍有有效签到点', () async {
    client.remoteCoreData[CoreSlotId.bykcChosen] = signPage(
      BykcSignKind.signOut,
    );
    await read(BridgeRecordTopic.boyaChosen);
    after = () {
      client.remoteCoreData[CoreSlotId.bykcChosen] = signPage(
        BykcSignKind.signOut,
        hasPoint: false,
      );
    };
    await run(
      BridgeAiBusiness.bykcSignOut,
      term: '这门',
      field: 'previous',
      prompt: '帮我签退这门',
    );
    expect(confirms, 1);
    expect(writes.sent, isEmpty);
  });
  test('从已选课卡片只办理本次确认的有效签退', () async {
    client.remoteCoreData[CoreSlotId.bykcChosen] = signPage(
      BykcSignKind.signOut,
    );
    await read(BridgeRecordTopic.boyaChosen);
    await run(
      BridgeAiBusiness.bykcSignOut,
      term: '这门',
      field: 'previous',
      prompt: '帮我签退这门',
    );
    expect(confirms, 1);
    expect(writes.sent, [BykcSignKind.signOut]);
  });
  test('按卡片序号续借同名图书，逐笔确认后只交付真实编号', () async {
    final card = await read(BridgeRecordTopic.loans);
    expect(card.rows, hasLength(2));
    expect(
      await run(BridgeAiBusiness.loanRenew, prompt: '帮我续借第二本', term: '第二本'),
      contains('续借到'),
    );
    expect((writes.sent.single as LibraryLoanRenewRequest).loanId, 'b');
    expect(confirms, 1);
  });
  test('换会话、过期、权限撤回或前轮不唯一不能提交', () async {
    await read(BridgeRecordTopic.loans);
    await run(BridgeAiBusiness.loanRenew, key: Object());
    turn = window.begin(session);
    await read(BridgeRecordTopic.loans);
    await read(BridgeRecordTopic.loans);
    await run(BridgeAiBusiness.loanRenew);
    turn = window.begin(session);
    await read(BridgeRecordTopic.loans);
    now = now.add(const Duration(days: 1));
    await run(BridgeAiBusiness.loanRenew);
    turn = window.begin(session);
    await read(BridgeRecordTopic.loans);
    after = () {
      active = false;
    };
    await run(BridgeAiBusiness.loanRenew);
    expect(writes.sent, isEmpty);
  });
  test('序号与操作必须对得上，重复或失效的上轮指代不得回退到唯一在借候选', () async {
    for (final term in ['第三本', '它', '二']) {
      turn = window.begin(session);
      await read(BridgeRecordTopic.loans);
      await run(
        BridgeAiBusiness.loanRenew,
        term: term,
        field: term == '它' ? 'previous' : 'previousRow',
        prompt: term == '二' ? '请续借第十二本' : '请续借$term',
      );
    }
    turn = window.begin(session);
    await read(BridgeRecordTopic.loans);
    await run(BridgeAiBusiness.bykcSelect);
    expect(writes.sent, isEmpty);
  });
  test('复查原列表，确认期间换序或换号时不按新序号提交', () async {
    for (final replacement in [
      loans.reversed.toList(),
      [loans.first, const LibraryLoan(id: 'c', title: '算法', canRenewTimes: 2)],
    ]) {
      turn = window.begin(session);
      client.remoteDynamicData[const LibraryLoansKey()] = loans;
      store
          .dynamicSlot<List<LibraryLoan>>(const LibraryLoansKey())
          .seed(loans, updatedAt: now);
      await read(BridgeRecordTopic.loans);
      after = () {
        client.remoteDynamicData[const LibraryLoansKey()] = replacement;
      };
      await run(BridgeAiBusiness.loanRenew);
    }
    expect(writes.sent, isEmpty);
  });
  test('博雅列表按余量排序后选第二门，不能套用在线列表的第二个位置', () async {
    client.remoteDynamicData[const BykcCoursesKey(all: true)] = businessPage([
      for (final id in [1, 2])
        FeatureDetail(
          title: '课程$id',
          actions: [
            BykcSelectAction(
              courseId: id,
              eligibility: ActionEligibility.allowed,
            ),
          ],
          presentation: BykcCoursePresentation(
            id: id,
            courseName: '课程$id',
            courseMaxCount: 10,
            courseCurrentCount: 5 - id,
            status: BykcCourseStatus.available,
          ),
        ),
    ]);
    final card = await read(BridgeRecordTopic.boya);
    expect(card.rows.last.title, '课程1');
    expect(
      await run(
        BridgeAiBusiness.bykcSelect,
        term: '第二门',
        prompt: '帮我选上第二门',
        full: true,
      ),
      contains('合成回执'),
    );
    expect((writes.sent.single as BykcSelectAction).courseId, 1);
    expect(confirms, 0);
  });
  test('泛指取消仅交付卡片对应的预约和实时允许动作', () async {
    client.remoteDynamicData[const LibbookBookingsKey()] = businessPage([
      for (final id in ['甲', '乙'])
        FeatureDetail(
          title: '座位$id',
          actions: [
            LibbookCancelAction(
              bookingId: id,
              page: 1,
              limit: 20,
              eligibility: ActionEligibility.allowed,
            ),
          ],
          presentation: LibbookBookingPresentation(
            id: id,
            name: '图书馆',
            areaName: '西区',
            seatNumber: id,
            day: '周五',
            beginTime: '09:00',
            endTime: '10:00',
            status: null,
            statusName: '待使用',
          ),
        ),
    ]);
    await read(BridgeRecordTopic.seats);
    await run(BridgeAiBusiness.bookingCancel, prompt: '把第二项取消');
    expect(writes.sent, ['乙']);
  });

  test('先缩小清单，再委托办理唯一对象，不得在第三轮重放', () async {
    await read(BridgeRecordTopic.loans);
    turn = window.begin(session);
    await reader.request(
      const BridgeRecordQuery(
        topic: BridgeRecordTopic.previous,
        evidence: BridgeRecordSpan(start: 0, end: 4),
        row: 2,
      ),
      selected: null,
      prompt: '看第二本',
      owner: '甲',
      valid: () async => true,
      deliver: (_) {},
      turn: turn,
    );
    final next = window.begin(session);
    for (var i = 0; i < 2; i++) {
      await run(
        BridgeAiBusiness.loanRenew,
        prompt: '帮我续借它',
        term: '它',
        field: 'previous',
        previous: next,
      );
    }
    expect((writes.sent.single as LibraryLoanRenewRequest).loanId, 'b');
  });
  test('隔离复核漏掉序号时即使实时只剩一项也不提交', () async {
    await read(BridgeRecordTopic.loans);
    client.remoteDynamicData[const LibraryLoansKey()] = [loans.first];
    await service.runVerified(
      decisionFor(BridgeAiBusiness.loanRenew),
      AiBusinessInteraction(
        choose: (_) async => 0,
        confirm: (_, _) async => true,
      ),
      sources: BusinessSources(previous: window.begin(session)),
      prompt: '续借第二本',
      fullAccess: true,
      current: () async => true,
    );
    expect(writes.sent, isEmpty);
  });

  test('普通聊天从真实卡片续借，核对只接收本人新消息，不消费回答中编造的编号', () async {
    final accounts = await savedAccounts() as SecureLocalAccountStore;
    final account = (await accounts.read())!.account!;
    final history = FakeAiHistory();
    final outcomes = <BridgeAiBusinessStatus>[];
    final assistant = AccountAssistant(
      AiProfileStore(accounts.materials, account.id),
      configDir: '/fixture',
      records: reader,
      business: service,
      resources: store,
      checkInput: ({required text}) => false,
      openHistory: ({required configDir, required accountId}) async => history,
      open:
          ({
            required baseUrl,
            required model,
            required apiKey,
            required options,
            required SharedAccountBinding binding,
          }) async => _Turn(outcomes),
    );
    addTearDown(assistant.dispose);
    await assistant.save(
      const AiModelProfile(
        id: '',
        name: '示例',
        baseUrl: 'https://example.org',
        model: 'demo',
      ),
      'fixture',
    );
    final selected = (await assistant.profiles()).single;
    final cards = <AiToolCard>[];
    Future<List<String>> chat(int i, String text) => assistant
        .chat(
          text,
          expectedProfile: selected,
          conversationId: '对话',
          tools: AiTurnTools(
            onCard: cards.add,
            onBusiness: () => AiBusinessInteraction(
              choose: (_) async => fail('无需重选'),
              confirm: (_, _) async => true,
            ),
            agenda: AiAgendaTurn(
              session: session,
              number: i,
              confirm: (_, _) async => false,
              onReceipt: (_, _) {},
            ),
          ),
        )
        .toList();
    await chat(1, '在借图书');
    expect(cards.single.rows, hasLength(2));
    expect(await chat(2, '帮我续借第二本'), contains(contains('续借到')));
    expect((writes.sent.single as LibraryLoanRenewRequest).loanId, 'b');
    expect(outcomes, [BridgeAiBusinessStatus.applied]);
  });

  test('由余座清单限定图书馆，不改读另一馆；场馆清单同样按本机 ID 进入下一步', () async {
    final date = homeDateKey(homeCampusTime(now));
    client.remoteDynamicData[LibbookLibrariesKey(date)] = businessPage([
      for (final id in ['甲', '乙'])
        FeatureDetail(
          title: id,
          presentation: LibbookLibraryPresentation(
            id: id,
            name: id,
            freeNum: 1,
            totalNum: 3,
            queryDate: date,
            storeys: const [],
          ),
        ),
    ]);
    final areas = LibbookAreasKey(premisesId: '乙', day: date);
    client.remoteDynamicData[areas] = businessPage([]);
    await read(BridgeRecordTopic.libraries);
    await run(BridgeAiBusiness.seatReserve);
    expect(client.fetchedDynamicSlots, contains(areas));
    turn = window.begin(session);
    client.remoteDynamicData[const CgyySitesKey()] = businessPage([
      for (final id in [1, 2])
        FeatureDetail(
          title: '场馆',
          presentation: CgyySitePresentation(
            id: id,
            campusName: '校区',
            siteName: '场馆$id',
            venueName: '合成',
            queryDate: date,
          ),
        ),
    ]);
    final day = CgyyDayKey(siteId: 2, date: date);
    client.remoteDynamicData[day] = businessPage([]);
    await read(BridgeRecordTopic.venues);
    await run(BridgeAiBusiness.venueReserve);
    expect(client.fetchedDynamicSlots, contains(day));
    expect(writes.sent, isEmpty);
  });
}

class _Turn extends FakeAssistantTurn {
  _Turn(this.outcomes);
  final List<BridgeAiBusinessStatus> outcomes;
  @override
  Future<bool> businessCurrent({
    required BridgeAiConversation conversation,
  }) async => true;
  @override
  Future<bool> recordBusiness({
    required BridgeAiConversation conversation,
    required BridgeAiBusinessStatus status,
  }) async {
    outcomes.add(status);
    return true;
  }

  late int number;
  @override
  Future<BridgeAiAgendaReceipt?> prepareActions({
    required BridgeAiConversation conversation,
    required BridgeAiAgendaInput input,
    required FutureOr<BridgeAiAgendaReply> Function(BridgeAiAgendaRequest) host,
  }) async {
    number = input.number.toInt();
    return null;
  }

  @override
  Stream<BridgeAiChunk> chat({
    required String prompt,
    required BridgeAiConversation conversation,
  }) async* {
    if (number == 1) {
      await read!(
        const BridgeRecordQuery(
          topic: BridgeRecordTopic.loans,
          evidence: BridgeRecordSpan(start: 0, end: 4),
        ),
      );
      yield const BridgeAiChunk(text: '第二本编号为 a');
    }
  }

  @override
  Future<BridgeAiNext> finishActions({
    required BridgeAiConversation conversation,
  }) async => BridgeAiNext(
    business: number == 2 ? BridgeAiBusiness.loanRenew : null,
    requestCampus: false,
    chooseCampus: false,
  );
  @override
  Future<BridgeAiBusinessDecision?> verifyBusiness({
    required String prompt,
    required BridgeAiBusiness proposed,
  }) async {
    expect(prompt, '帮我续借第二本');
    expect(proposed, BridgeAiBusiness.loanRenew);
    return BridgeAiBusinessDecision(
      allowChoice: false,
      fields: const ['previousRow'],
      preferred: const [],
      plan: BridgeAiBusinessPlan(
        operation: proposed,
        terms: const ['第二本'],
        exclude: const [],
      ),
    );
  }
}
