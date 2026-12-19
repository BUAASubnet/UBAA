import 'package:ubaa_app/src/services/assistant_types.dart';
import 'package:ubaa_app/src/services/agent/adapters/agenda_adapter.dart';
import 'package:ubaa_app/src/services/agent/adapters/assignments_adapter.dart';
import 'package:ubaa_app/src/services/agent/adapters/schedule_adapter.dart';
import 'package:ubaa_app/src/services/agent/host_resources.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/agenda/models.dart';
import 'package:ubaa_app/src/services/assistant_agenda_host.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';

const _route = ConnectionMode.webvpn;
AgendaTime _at(int hour) => agendaTime(DateTime.utc(2027, 6, 7, hour));

AgendaSource _source(
  AgendaFeature feature,
  AgendaCacheKind kind, {
  int age = 0,
}) {
  final time = DateTime.now().millisecondsSinceEpoch ~/ 1000 - age;
  return AgendaSource(
    feature: feature,
    missingScopes: [],
    unprojectableCount: 0,
    observations: [
      AgendaObservation(
        scope: AgendaCacheScope(route: _route, kind: kind),
        fetchedAt: time,
        lastVerifiedAt: time,
        lastAttemptAt: time,
        lastAttemptSucceeded: true,
        completeness: AgendaCompleteness.complete,
      ),
    ],
  );
}

AgendaEntry _room({bool active = true, bool partial = false}) {
  final timing = AgendaTiming(
    kind: AgendaTimingKind.period,
    start: _at(9),
    end: partial ? null : _at(11),
  );
  return AgendaEntry(
    timing: timing,
    soon: false,
    completed: false,
    hidden: false,
    school: SchoolAgendaItem(
      key: SchoolAgendaKey(source: 'cgyy', upstreamId: '1'),
      timing: timing,
      title: '合成研讨室',
      subtitle: '本机用途',
      statusLabel: '',
      homeTodo: active,
      upstreamStatus: AgendaUpstreamStatus(
        feature: AgendaFeature.cgyy,
        completed: false,
        orderStatus: active ? 1 : 2,
      ),
      navigation: AgendaNavigation(feature: AgendaFeature.cgyy, orderId: 1),
    ),
  );
}

class _Calendar implements AgendaBackend {
  int? orderAge;
  int academicAge = 0;
  final entries = <AgendaEntry>[];
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async => AgendaQueryResult(
    entries: entries,
    sources: [
      _source(
        AgendaFeature.schedule,
        AgendaCacheKind.scheduleWeek,
        age: academicAge,
      ),
      _source(AgendaFeature.exam, AgendaCacheKind.exams, age: academicAge),
      if (orderAge case final age?)
        _source(AgendaFeature.cgyy, AgendaCacheKind.cgyyOrders, age: age),
    ],
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}

void main() {
  late _Calendar calendar;
  late FakeBridgeSessionClient client;
  late ResourceStore store;
  late AgendaService api;
  late int asks;
  final reviews = <(int, bool)>[];
  setUp(() async {
    calendar = _Calendar();
    client = FakeBridgeSessionClient();
    store = ResourceStore(client: client);
    api = AgendaService(calendar);
    await api.openAccount('demo');
    addTearDown(api.dispose);
    addTearDown(store.dispose);
    asks = 0;
    reviews.clear();
  });
  test('无资源时校区未知，时间轴仅补读过期来源并保留缺失标记', () async {
    expect(agentCampus(null), BridgeAgentCampus.unknown);
    final adapter = AgentScheduleAdapter(
      AgentAssignmentsAdapter(store),
      AgentAgendaAdapter(api, store: store, route: _route),
    );
    Future<BridgeTimeline> load() async => (await adapter.timeline(
      const BridgeTimelineQuery(
        startDate: '2027-06-07',
        endDate: '2027-06-07',
        sources: BridgeTimelineSource.values,
      ),
      () async => true,
    )).timeline!;
    calendar.orderAge = 0;
    expect((await load()).missingSources, isEmpty);
    expect(client.fetchedDynamicSlots, isEmpty);
    calendar.orderAge = 86400;
    final result = await load();
    expect(result.stale, isTrue);
    expect(result.missingSources, [BridgeTimelineSource.bookings]);
    expect(client.fetchedDynamicSlots, [const CgyyOrdersKey()]);
  });
  test('时间轴按请求补查相交教学周和考试，轮次失效后不再刷新', () async {
    calendar.academicAge = 86400;
    store.scheduleWeeks.seed(
      const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '第一周',
            presentation: WeekPresentation(
              requestTerm: 'T',
              responseTerm: 'T',
              number: 1,
              current: true,
              startDate: '2027-06-07',
              endDate: '2027-06-13',
            ),
          ),
        ],
      ),
      updatedAt: store.currentTimestamp(),
    );
    final adapter = AgentScheduleAdapter(
      AgentAssignmentsAdapter(store),
      AgentAgendaAdapter(api, store: store, route: _route),
    );
    const query = BridgeTimelineQuery(
      startDate: '2027-06-07',
      endDate: '2027-06-07',
      sources: [BridgeTimelineSource.courses, BridgeTimelineSource.exams],
    );
    final cached = await adapter.timeline(query, () async => false);
    expect(cached.timeline!.stale, isTrue);
    expect(client.fetchedDynamicSlots, isEmpty);
    final refreshed = await adapter.timeline(query, () async => true);
    expect(client.fetchedDynamicSlots, [
      const ScheduleWeekKey(term: 'T', week: 1),
      const ExamArrangementKey('T'),
    ]);
    expect(refreshed.timeline!.missingSources, query.sources);
  });
  test('创建日程前补查缺失场馆，无法核实时在确认卡提示', () async {
    final adapter = AgentAgendaAdapter(
      api,
      store: store,
      route: _route,
      review: ({required target, required rows, required created}) =>
          const BridgeAgendaReview(matches: [], conflicts: []),
    );
    final resources = AgentHostResourceStore();
    addTearDown(resources.close);
    final reply = await adapter.prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.create,
        title: '组会',
        start: '2027-06-07T09:00:00',
        end: '2027-06-07T10:00:00',
      ),
      resources,
      () async => true,
    );
    expect(client.fetchedDynamicSlots, [const CgyyOrdersKey()]);
    expect(reply.prepared!.confirmation.conflicts, contains('部分学校日程未核实'));
  });
  Future<bool> check({bool edit = false, bool allow = true}) async {
    final host = AssistantAgendaHost(
      api,
      (build) async {
        final (:conflicts, :incomplete) = build((_) {}).check!;
        reviews.add((conflicts.length, incomplete));
        return false;
      },
      () async => true,
      () => fail('核对不写入'),
      store: store,
      route: _route,
      term: 'T',
      refresh: (
        current: () => true,
        authorize: () async {
          asks++;
          return allow;
        },
      ),
    );
    BridgeAgendaContent event(int start) => toAgendaContent(
      AgendaContent(
        title: '合成日程',
        kind: AgendaKind.event,
        allDay: false,
        start: _at(start),
        end: _at(start + 1),
      ),
    );
    final response = await host.call(
      BridgeAiAgendaRequest(
        action: BridgeAiAgendaAction.reviewConflicts,
        id: edit ? '原日程' : null,
        before: edit ? event(7) : null,
        after: event(10),
      ),
    );
    return response.confirmed;
  }

  test('北京缺订单，拒绝补读或读取失败均不能全权放行', () async {
    expect(await check(allow: false), isFalse);
    expect(asks, 1);
    expect(client.fetchedDynamicSlots, isEmpty);
    client.onFetchDynamicSlot = (_, _, _) async => throw StateError('合成读取失败');
    expect(await check(), isFalse);
    expect(client.fetchedDynamicSlots, [const CgyyOrdersKey()]);
    expect(reviews, [(0, true), (0, true)]);
  });
  test('改期时只补读已过期的预约，按读回的实际冲突复核', () async {
    calendar.orderAge = 300;
    client.onFetchDynamicSlot = (_, _, _) async {
      calendar.orderAge = 0;
      calendar.entries.add(_room());
      return const FeatureResult.success(resolvedRoute: _route);
    };
    expect(await check(edit: true), isFalse);
    expect(client.fetchedDynamicSlots, [const CgyyOrdersKey()]);
    expect(reviews, [(1, false)]);
  });
  test('已取消订单不阻塞创建，时段残缺的有效订单不能证明空闲', () async {
    calendar.orderAge = 0;
    calendar.entries.add(_room(active: false));
    expect(await check(), isTrue);
    expect(asks, 0);
    calendar.entries.add(_room(partial: true));
    expect(await check(allow: false), isFalse);
    expect(reviews, [(0, true)]);
  });
  test('杭州不需要北京订单，切回北京时照常核对', () async {
    store.accountScopeSnapshot = const AccountScope(
      detectedCampus: CampusArea.hangzhou,
    );
    calendar.entries.add(_room());
    expect(await check(), isTrue);
    expect(asks, 0);
    store.accountScopeSnapshot = const AccountScope(
      detectedCampus: CampusArea.hangzhou,
      campusPreference: CampusPreference.beijing,
    );
    expect(await check(allow: false), isFalse);
    expect(reviews, [(1, true)]);
  });
}
