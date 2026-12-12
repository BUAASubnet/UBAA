import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import 'package:ubaa_app/src/bridge/agenda/models.dart';
import 'package:ubaa_app/src/services/assistant_agenda_host.dart';
import 'package:ubaa_app/src/services/assistant_campus.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

class _Agenda implements AgendaBackend {
  final drafts = <AgendaContent>[];
  final queries = <AgendaQuery>[];
  final entries = <AgendaEntry>[];
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async {
    queries.add(query);
    return AgendaQueryResult(entries: entries, sources: []);
  }

  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<AgendaItem> create(AgendaDraft draft, AgendaTime now) async {
    drafts.add(draft.content);
    return AgendaItem(
      id: 'item-${drafts.length}',
      content: draft.content,
      exdates: [],
      overrides: [],
      completions: [],
      createdAt: now,
      updatedAt: now,
      locallyModified: true,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}

void main() {
  for (final accepted in [false, true]) {
    test('缺课表时先请求许可，获准后用本账号 WebVPN 教学周补读并复核：$accepted', () async {
      final client = FakeBridgeSessionClient();
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      client.remoteCoreData[CoreSlotId.scheduleWeeks] =
          const FeatureResult.success(
            resolvedRoute: ConnectionMode.webvpn,
            details: [
              FeatureDetail(
                title: '合成周',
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
          );
      final backend = _Agenda();
      final api = AgendaService(backend);
      await api.openAccount('demo');
      addTearDown(api.dispose);
      var asks = 0;
      final host = AssistantAgendaHost(
        api,
        AiAgendaTurn(
          session: Object(),
          number: 1,
          confirm: (_, _) async => false,
          review: (_, _, _, _) async => false,
          onReceipt: (_, _) {},
        ),
        () async => true,
        () => fail('未确认'),
        store: store,
        refresh: (
          current: () => true,
          authorize: () async {
            asks++;
            return accepted;
          },
        ),
      );
      final draft = toAgendaContent(
        AgendaContent(
          kind: AgendaKind.event,
          title: '复习',
          allDay: false,
          start: agendaTime(DateTime.utc(2027, 6, 7, 9)),
          end: agendaTime(DateTime.utc(2027, 6, 7, 10)),
        ),
      );
      await host.call(
        BridgeAiAgendaRequest(
          action: BridgeAiAgendaAction.reviewConflicts,
          after: draft,
        ),
      );
      expect(asks, 1);
      expect(
        client.fetchedCoreSlots,
        accepted ? [CoreSlotId.scheduleWeeks] : isEmpty,
      );
      if (accepted) {
        expect(backend.queries.last.route, ConnectionMode.webvpn);
        expect(backend.queries.last.term, 'T');
        expect(
          client.fetchedDynamicSlots,
          contains(const ScheduleWeekKey(term: 'T', week: 1)),
        );
      } else {
        expect(client.fetchedDynamicSlots, isEmpty);
      }
    });
  }

  test('改期确认前查询跨日范围，拒绝后没有写入', () async {
    final backend = _Agenda();
    final api = AgendaService(backend);
    await api.openAccount('demo');
    addTearDown(api.dispose);
    var prompted = false;
    final host = AssistantAgendaHost(
      api,
      AiAgendaTurn(
        session: Object(),
        number: 1,
        confirm: (_, _) async {
          prompted = true;
          return false;
        },
        onReceipt: (_, _) {},
      ),
      () async => true,
      () => fail('未提交时不能刷新'),
      route: ConnectionMode.webvpn,
    );
    final draft = toAgendaContent(
      AgendaContent(
        kind: AgendaKind.event,
        title: '复习',
        allDay: false,
        start: agendaTime(DateTime.utc(2027, 6, 7, 23)),
        end: agendaTime(DateTime.utc(2027, 6, 8, 1)),
      ),
    );
    final reply = await host.call(
      BridgeAiAgendaRequest(
        action: BridgeAiAgendaAction.confirm,
        id: 'original',
        before: draft,
        after: draft,
      ),
    );
    expect(backend.queries, hasLength(1));
    expect(backend.queries.single.route, ConnectionMode.webvpn);
    expect(backend.queries.single.from, '2027-06-07');
    expect(backend.queries.single.to, '2027-06-09');
    expect(prompted, isTrue);
    expect(reply.confirmed, isFalse);
    expect(backend.drafts, isEmpty);
  });
  test('全部权限也核对重叠时段，改期不与自身、相邻和已完成事项冲突', () async {
    final backend = _Agenda();
    final api = AgendaService(backend);
    await api.openAccount('demo');
    addTearDown(api.dispose);
    AgendaContent item(String title, int hour) => AgendaContent(
      title: title,
      kind: AgendaKind.event,
      allDay: false,
      start: agendaTime(DateTime.utc(2027, 6, 7, hour)),
      end: agendaTime(DateTime.utc(2027, 6, 7, hour + 1)),
    );
    for (final (id, hour) in [
      ('原事项', 10),
      ('组会', 10),
      ('相邻', 11),
      ('完成', 10),
    ]) {
      final content = item(id, hour);
      backend.entries.add(
        AgendaEntry(
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: content.start,
            end: content.end,
          ),
          local: AgendaOccurrence(
            itemId: id,
            recurrenceId: content.start!.rfc3339,
            content: content,
            overridden: false,
          ),
          soon: false,
          completed: id == '完成',
          hidden: false,
        ),
      );
    }
    var seen = <String>[];
    var partial = false;
    final host = AssistantAgendaHost(
      api,
      AiAgendaTurn(
        session: Object(),
        number: 1,
        confirm: (_, _) async => fail('不应重复确认'),
        review: (_, _, conflicts, incomplete) async {
          seen = conflicts.map((e) => e.local!.itemId).toList();
          partial = incomplete;
          return false;
        },
        onReceipt: (_, _) {},
      ),
      () async => true,
      () => fail('拒绝时不得写入'),
      term: '合成学期',
    );
    final reply = await host.call(
      BridgeAiAgendaRequest(
        action: BridgeAiAgendaAction.reviewConflicts,
        id: '原事项',
        before: toAgendaContent(item('原事项', 9)),
        after: toAgendaContent(item('原事项', 10)),
      ),
    );
    expect(backend.queries.single.term, '合成学期');
    expect(seen, ['组会']);
    expect(partial, isTrue);
    expect(reply.confirmed, isFalse);
  });
  for (final selected in [false, true]) {
    test('手选或整批委托按核准步数交付，重复时段不重放：$selected', () async {
      final card = projectAiCard(
        const BridgeAiCard(
          studyId: 'local',
          title: '复习计划',
          range: '本周',
          rows: [
            BridgeAiCardRow(title: '第 1 项', timing: '周一上午'),
            BridgeAiCardRow(title: '第 2 项', timing: '周二上午'),
          ],
          sources: [
            BridgeAiStatus(
              source: BridgeAiSource.schedule,
              state: BridgeAiCoverage.complete,
            ),
          ],
          unknown: false,
        ),
      );
      expect(card.coverage, ['课表：完整']);
      expect(card.studyId, 'local');
      final backend = _Agenda();
      final api = AgendaService(backend);
      await api.openAccount('demo');
      addTearDown(api.dispose);
      var changes = 0;
      final host = AssistantAgendaHost(
        api,
        AiAgendaTurn(
          session: Object(),
          number: 2,
          selection: selected ? (cardId: card.studyId!, numbers: [1, 2]) : null,
          confirm: (_, _) async => true,
          onReceipt: (_, _) {},
        ),
        () async => true,
        () => changes++,
      );
      Future<BridgeAiAgendaReply> apply(int day) => host.call(
        BridgeAiAgendaRequest(
          action: BridgeAiAgendaAction.apply,
          batchSize: 2,
          after: toAgendaContent(
            AgendaContent(
              title: '复习',
              kind: AgendaKind.event,
              allDay: false,
              start: agendaTime(DateTime.utc(2027, 6, day, 9)),
              end: agendaTime(DateTime.utc(2027, 6, day, 10)),
            ),
          ),
        ),
      );
      expect((await apply(7)).appliedId, 'item-1');
      expect((await apply(7)).appliedId, isNull);
      expect((await apply(8)).appliedId, 'item-2');
      expect((await apply(9)).appliedId, isNull);
      expect(backend.drafts.length, 2);
      expect(changes, 2);
    });
  }
}
