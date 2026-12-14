import 'package:ubaa_app/src/services/agent/adapters/domain_reader.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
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
  });

  Future<BridgeAcademicPage> read({String? term, String? filter}) {
    final generation = store.sessionGeneration;
    return DomainReader(
      store,
      client,
      () async => authorized && store.sessionGeneration == generation,
      'fixture',
    ).academic(
      BridgeAcademicRequest(
        scope: BridgeAcademicScope.grades,
        allTerms: true,
        term: term,
        query: filter,
      ),
    );
  }

  test('全学期合并实际课程学分，筛选后重算', () async {
    final page = await read();
    expect(page.statistics!.gpa, 1.75);
    expect(page.statistics!.totalCredits, 6);
    expect(page.grades!.map((grade) => grade.term), ['a', 'a', 'b']);
    expect(page.partial, isFalse);
    final filtered = await read(filter: '代数');
    expect(filtered.statistics!.gpa, 4);
    expect(filtered.grades!.single.course, '代数');
    expect(client.fetchedDynamicSlots, hasLength(2));
  });
  test('学期不符时只统计已核实学期', () async {
    client.remoteDynamicData[second] = spring;
    final page = await read();
    expect(page.partial, isTrue);
    expect(page.statistics!.gpa, 4);
    expect(page.grades, hasLength(2));
  });
  test('索引缺失时不能把默认学期当作累计成绩', () async {
    client.remoteCoreData[CoreSlotId.scheduleTerms] =
        const FeatureResult.empty();
    await expectLater(read(), throwsFormatException);
    expect(client.fetchedCoreSlots, [CoreSlotId.scheduleTerms]);
  });

  test('全学期只用于成绩且不能指定单学期', () async {
    await expectLater(read(term: '2026'), throwsFormatException);
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.fetchedDynamicSlots, isEmpty);
  });

  test('学期索引返回时授权撤销，不再读取任何成绩', () async {
    client.onFetchCoreSlot = (_, _, _) async {
      authorized = false;
      return index;
    };
    await expectLater(read(), throwsFormatException);
    expect(client.fetchedDynamicSlots, isEmpty);
  });

  test('分学期读取期间同号会话代次变化不交付', () async {
    client.onFetchDynamicSlot = (key, _, _) async {
      if (key == first) store.attachClient(client, accountId: 'fixture');
      return key == first ? spring : autumn;
    };
    await expectLater(read(), throwsFormatException);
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
    await expectLater(read(), throwsFormatException);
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
    final page = await read();
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.fetchedDynamicSlots, [const GradesOverviewKey()]);
    expect(page.statistics!.gpa, 3.2);
  });
}
