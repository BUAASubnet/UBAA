import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  const index = FeatureResult.success(
    details: [
      FeatureDetail(
        title: '春季',
        presentation: TermPresentation(code: 'a', selected: false, index: 0),
      ),
      FeatureDetail(
        title: '秋季',
        presentation: TermPresentation(code: 'b', selected: true, index: 1),
      ),
    ],
  );
  const first = GradesTermKey('a'), second = GradesTermKey('b');
  const spring = FeatureResult.success(
    overview: GradesTermOverview(
      requestTerm: 'a',
      termCode: 'a',
      grades: [
        GradePresentation(
          termCode: 'a',
          courseName: '代数',
          score: '100',
          credit: 1,
        ),
        GradePresentation(
          termCode: 'a',
          courseName: '实践',
          score: '通过',
          credit: 2,
        ),
      ],
    ),
  );
  const autumn = FeatureResult.success(
    overview: GradesTermOverview(
      requestTerm: 'b',
      termCode: 'b',
      grades: [
        GradePresentation(
          termCode: 'b',
          courseName: '物理',
          score: '60',
          credit: 3,
        ),
      ],
    ),
  );
  late FakeBridgeSessionClient client;
  late ResourceStore store;
  late List<AiToolCard> cards;
  late bool authorized;
  setUp(() {
    client = FakeBridgeSessionClient(accountId: 'fixture')
      ..remoteCoreData[CoreSlotId.scheduleTerms] = index
      ..remoteCoreData[CoreSlotId.grades] = autumn
      ..remoteDynamicData[first] = spring
      ..remoteDynamicData[second] = autumn;
    store = ResourceStore(client: client)
      ..accountScopeSnapshot = const AccountScope(
        academic: StudentKind.undergraduate,
      );
    addTearDown(store.dispose);
    authorized = true;
    cards = [];
  });

  const prompt = '从入学到现在我的绩点如何';
  const all = BridgeRecordSpan(start: 0, end: 6);
  Future<BridgeRecordState> read({
    BridgeRecordTopic topic = BridgeRecordTopic.grades,
    BridgeRecordSpan? allTerms = all,
    BridgeRecordSpan? term,
    BridgeRecordSpan? filter,
    String text = prompt,
  }) => AssistantRecords(store, client).request(
    BridgeRecordQuery(
      topic: topic,
      evidence: BridgeRecordSpan(start: 0, end: text.runes.length),
      allTerms: allTerms,
      term: term,
      filter: filter,
    ),
    selected: null,
    prompt: text,
    owner: 'fixture',
    valid: () async => authorized,
    deliver: cards.add,
  );

  test('全部学期合并实际课程学分算 GPA，明细留在本机，筛选按课程重算', () async {
    expect(await read(), BridgeRecordState.shown);
    expect(client.fetchedCoreSlots, [CoreSlotId.scheduleTerms]);
    expect(client.fetchedDynamicSlots, unorderedEquals([first, second]));
    final card = cards.single;
    expect(card.range, '全部学期');
    expect(card.rows.first.timing, contains('GPA 1.75'));
    expect(card.rows.first.timing, contains('合计 6'));
    expect(card.rows.skip(1).map((r) => r.source), ['a', 'a', 'b']);
    expect(card.unknown, isFalse);
    cards.clear();
    expect(
      await read(
        text: '从入学到现在代数成绩',
        filter: const BridgeRecordSpan(start: 6, end: 8),
      ),
      BridgeRecordState.shown,
    );
    expect(cards.single.rows.first.timing, contains('GPA 4'));
    expect(cards.single.rows.last.title, '代数');
    expect(client.fetchedDynamicSlots, hasLength(2));
  });

  test('缺学期或回执学期不符时仅展示已核实学期，不能把部分统计当作全部', () async {
    client.remoteDynamicData[second] = spring;
    expect(await read(), BridgeRecordState.partial);
    expect(cards.single.unknown, isTrue);
    expect(cards.single.coverage, contains('部分统计 · 已读取 1/2 个学期'));
    expect(cards.single.rows.first.timing, contains('GPA 4'));
    expect(cards.single.rows, hasLength(3));
  });

  test('索引缺失时不能把默认学期当作累计成绩', () async {
    client.remoteCoreData[CoreSlotId.scheduleTerms] =
        const FeatureResult.empty();
    expect(await read(), BridgeRecordState.unavailable);
    expect(cards.single.rows, isEmpty);
    expect(client.fetchedCoreSlots, [CoreSlotId.scheduleTerms]);
  });

  test('冲突、越界或非成绩范围都不启动查询', () async {
    expect(await read(term: all), BridgeRecordState.needsSelection);
    expect(
      await read(allTerms: const BridgeRecordSpan(start: 0, end: 80)),
      BridgeRecordState.needsSelection,
    );
    expect(
      await read(topic: BridgeRecordTopic.health),
      BridgeRecordState.needsSelection,
    );
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.fetchedDynamicSlots, isEmpty);
    expect(cards, isEmpty);
  });

  test('学期索引返回时授权撤销，不再读取任何成绩', () async {
    client.onFetchCoreSlot = (_, _, _) async {
      authorized = false;
      return index;
    };
    expect(await read(), BridgeRecordState.cancelled);
    expect(client.fetchedDynamicSlots, isEmpty);
    expect(cards, isEmpty);
  });

  test('分学期读取期间同号会话代次变化不交付', () async {
    client.onFetchDynamicSlot = (key, _, _) async {
      if (key == first) store.attachClient(client, accountId: 'fixture');
      return key == first ? spring : autumn;
    };
    expect(await read(), BridgeRecordState.cancelled);
    expect(cards, isEmpty);
  });

  test('任一学期来源账号错误时整卡作废', () async {
    client.remoteDynamicData[second] = FeatureResult.success(
      overview: autumn.overview,
      evidence: DataEvidence(
        accountId: 'other',
        origin: DataOrigin.persisted,
        fetchedAt: DateTime.now(),
        complete: true,
        savedForOffline: true,
      ),
    );
    expect(await read(), BridgeRecordState.cancelled);
    expect(cards, isEmpty);
  });

  test('研究生全学期仍采用研究生成绩总览提供的统计', () async {
    store.accountScopeSnapshot = const AccountScope(
      academic: StudentKind.graduate,
    );
    client.remoteDynamicData[const GradesOverviewKey()] =
        const FeatureResult.success(
          overview: GraduateGradesOverview(
            grades: [
              GradePresentation(courseName: '合成课程', score: '60', credit: 1),
            ],
            terms: [],
            statistics: GraduateGradeStatistics(
              gpa: 3.2,
              averageScore: 85,
              gpaCredits: 1,
              averageCredits: 1,
            ),
          ),
        );
    expect(await read(), BridgeRecordState.shown);
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.fetchedDynamicSlots, [const GradesOverviewKey()]);
    expect(cards.single.rows.first.timing, contains('GPA 3.2'));
  });
}
