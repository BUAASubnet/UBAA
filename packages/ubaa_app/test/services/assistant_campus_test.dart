import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant_campus.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  late FakeBridgeSessionClient client;
  late ResourceStore store;
  const term = 'fixture';
  const weeks = FeatureResult.success(
    details: [
      FeatureDetail(
        title: '第一周',
        presentation: WeekPresentation(
          requestTerm: term,
          responseTerm: term,
          number: 1,
          current: true,
          startDate: '2026-12-07',
          endDate: '2026-12-13',
        ),
      ),
      FeatureDetail(
        title: '第二周',
        presentation: WeekPresentation(
          requestTerm: term,
          responseTerm: term,
          number: 2,
          current: false,
          startDate: '2026-12-14',
          endDate: '2026-12-20',
        ),
      ),
    ],
  );
  setUp(() {
    client = FakeBridgeSessionClient();
    store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store.scheduleWeeks.seed(weeks, updatedAt: DateTime.now());
  });
  BridgeAiRefresh request(List<BridgeAiSource> sources) => BridgeAiRefresh(
    term: term,
    from: '2026-12-13',
    to: '2026-12-14',
    sources: sources,
  );
  test('校园查询传入各刷新来源的有效期，五分钟前的考试仍有效', () {
    final input = AssistantCampus.inputFor(store, null);
    expect(input.term, term);
    expect(
      input.examTtlSeconds,
      const ExamArrangementKey(term).staleTime.inSeconds,
    );
    expect(
      input.scheduleTtlSeconds,
      CoreSlotId.scheduleWeek.staleTime.inSeconds,
    );
    expect(
      input.spocTtlSeconds,
      CoreSlotId.spocAssignments.staleTime.inSeconds,
    );
    expect(
      input.judgeTtlSeconds,
      CoreSlotId.judgeSummaries.staleTime.inSeconds,
    );
    expect(input.scheduleTtlSeconds, CoreSlotId.cgyyOrders.staleTime.inSeconds);
    const age = Duration(minutes: 5);
    expect(input.examTtlSeconds, greaterThan(age.inSeconds));
    expect(input.scheduleTtlSeconds, lessThan(age.inSeconds));
  });
  test('缺课表只补相交周，结束日不含在内，不刷新整页', () async {
    final result = await AssistantCampus.refresh(
      store,
      request([BridgeAiSource.schedule]),
      () => true,
    );
    expect(result.map((w) => w.serialNumber), [1, 2]);
    expect(client.fetchedDynamicSlots, [
      const ScheduleWeekKey(term: term, week: 1),
    ]);
    expect(client.fetchedCoreSlots, isEmpty);
  });
  test('只刷新缺失来源，不替用户打开作业详情或切换查询', () async {
    await AssistantCampus.refresh(
      store,
      request([BridgeAiSource.spoc, BridgeAiSource.judge, BridgeAiSource.exam]),
      () => true,
    );
    expect(
      client.fetchedCoreSlots,
      unorderedEquals([CoreSlotId.spocAssignments, CoreSlotId.judgeSummaries]),
    );
    expect(client.fetchedDynamicSlots, [const ExamArrangementKey(term)]);
  });
  const first = FeatureResult.success(
    resolvedRoute: ConnectionMode.webvpn,
    pagination: FeaturePagination(page: 1, size: 20, total: 21, totalPages: 2),
    details: [FeatureDetail(title: '本机预约')],
  );
  test('研讨室按订单分页补读一次，不读取详情或改动首页', () async {
    client.remoteDynamicData[const CgyyOrdersKey()] = first;
    await AssistantCampus.refresh(
      store,
      request([BridgeAiSource.cgyy, BridgeAiSource.cgyy]),
      () => true,
    );
    expect(client.fetchedDynamicSlots, [
      const CgyyOrdersKey(),
      const CgyyOrdersKey(page: 1),
    ]);
    expect(client.fetchedCoreSlots, isEmpty);
    final card = projectAiCard(
      const BridgeAiCard(
        title: '可用时段',
        range: '',
        rows: [],
        unknown: true,
        sources: [
          BridgeAiStatus(
            source: BridgeAiSource.cgyy,
            state: BridgeAiCoverage.partial,
          ),
        ],
      ),
    );
    expect(card.coverage, ['北京研讨室预约：部分可用']);
    expect(card.unknown, isTrue);
  });
  test('研讨室第一页返回时已切号，不再补读下一页', () async {
    var current = true;
    client.onFetchDynamicSlot = (_, _, _) async {
      current = false;
      return first;
    };
    await AssistantCampus.refresh(
      store,
      request([BridgeAiSource.cgyy]),
      () => current,
    );
    expect(client.fetchedDynamicSlots, [const CgyyOrdersKey()]);
  });
  test('杭州校区不补读北京研讨室订单', () async {
    store.accountScopeSnapshot = const AccountScope(
      detectedCampus: CampusArea.hangzhou,
    );
    await AssistantCampus.refresh(
      store,
      request([BridgeAiSource.cgyy]),
      () => true,
    );
    expect(client.fetchedDynamicSlots, isEmpty);
  });
  test('取消或切号后不进入新账号的刷新', () async {
    await AssistantCampus.refresh(
      store,
      request([BridgeAiSource.exam, BridgeAiSource.schedule]),
      () => false,
    );
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.fetchedDynamicSlots, isEmpty);
  });
  test('教学周超过查询有效期时，先按原学期更新周次再补相交周', () async {
    store.scheduleWeeks.seed(
      weeks,
      updatedAt: DateTime.now().subtract(
        const Duration(minutes: 4, seconds: 30),
      ),
    );
    client.remoteDynamicData[const ScheduleWeeksKey(term)] = weeks;
    await AssistantCampus.refresh(
      store,
      request([BridgeAiSource.schedule]),
      () => true,
    );
    expect(client.fetchedDynamicSlots, [
      const ScheduleWeeksKey(term),
      const ScheduleWeekKey(term: term, week: 1),
    ]);
  });
  test('无学期时只按已批准的查询读取教学周和要求的日期', () async {
    final cold = ResourceStore(client: client);
    addTearDown(cold.dispose);
    client.remoteCoreData[CoreSlotId.scheduleWeeks] = weeks;
    final updated = await AssistantCampus.refresh(
      cold,
      const BridgeAiRefresh(
        term: '',
        from: '2026-12-13',
        to: '2026-12-14',
        sources: [BridgeAiSource.schedule],
      ),
      () => true,
    );
    expect(updated.first.term, term);
    expect(client.fetchedCoreSlots, [CoreSlotId.scheduleWeeks]);
    expect(client.fetchedDynamicSlots, [
      const ScheduleWeekKey(term: term, week: 1),
    ]);
  });
  test('空学期首次补读后，同轮只允许补出的学期或原来的空请求', () async {
    final cold = ResourceStore(client: client);
    addTearDown(cold.dispose);
    client.remoteCoreData[CoreSlotId.scheduleWeeks] = weeks;
    var active = true;
    final refresh = AssistantCampus.refreshForTurn(
      cold,
      AssistantCampus.inputFor(cold, null).term,
      () async => true,
      () => active,
    );
    BridgeAiRefresh exams(String value) => BridgeAiRefresh(
      term: value,
      from: '2026-12-13',
      to: '2026-12-14',
      sources: [BridgeAiSource.exam],
    );
    expect(await refresh(exams(term)), isEmpty);
    expect((await refresh(exams(''))).first.term, term);
    expect(await refresh(exams('其他学期')), isEmpty);
    expect(
      (await refresh(
        request([BridgeAiSource.schedule]),
      )).map((w) => w.serialNumber),
      [1, 2],
    );
    expect((await refresh(exams(''))).first.term, term);
    active = false;
    expect(await refresh(exams(term)), isEmpty);
    expect(client.fetchedCoreSlots, [CoreSlotId.scheduleWeeks]);
    expect(client.fetchedDynamicSlots, [
      const ExamArrangementKey(term),
      const ScheduleWeekKey(term: term, week: 1),
      const ExamArrangementKey(term),
    ]);
  });
}
