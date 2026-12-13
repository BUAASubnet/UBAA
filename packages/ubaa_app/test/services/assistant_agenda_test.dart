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
  AgendaItem? stored;
  final marks = <(String, String?, bool)>[];
  @override
  Future<void> complete(
    String itemId,
    AgendaTime? at,
    bool completed,
    AgendaTime now,
  ) async {
    marks.add((itemId, at?.rfc3339, completed));
  }

  AgendaDraft? created;
  final edits = <(String, AgendaEditScope, String?, String?)>[];
  @override
  Future<String?> edit(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaContent content,
    String? rrule,
    AgendaTime now,
  ) async {
    edits.add((itemId, scope, at?.rfc3339, rrule));
    return scope == AgendaEditScope.thisAndFuture ? 'successor' : null;
  }

  @override
  Future<void> delete(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaTime now,
  ) async {
    edits.add((itemId, scope, at?.rfc3339, null));
  }

  @override
  Future<AgendaItem?> get(String itemId) async => stored;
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
    created = draft;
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
  test('本地恢复按原始发生时间交付一次，刷新一次，不能进入删除分支', () async {
    final data = _Agenda();
    final api = AgendaService(data);
    await api.openAccount('a');
    addTearDown(api.dispose);
    var updates = 0;
    final host = AssistantAgendaHost(
      api,
      AiAgendaTurn(
        session: Object(),
        number: 1,
        confirm: (_, _) async => fail('不能显示删除'),
        reviewTask: (task, done, school) async =>
            task.title == '实验' && !done && !school,
        onReceipt: (_, _) {},
      ),
      () async => true,
      () => updates++,
    );
    final at = toAgendaTime(agendaTime(DateTime.utc(2026, 12, 21, 8)));
    BridgeAiAgendaRequest request(BridgeAiAgendaAction action) =>
        BridgeAiAgendaRequest(
          action: action,
          id: 'task',
          before: BridgeAgendaContent(
            title: '实验',
            kind: BridgeAgendaKind.task,
            allDay: false,
            due: at,
          ),
          mark: BridgeAiTaskMark(
            origin: BridgeAiTaskOrigin.local,
            completed: false,
            at: at,
          ),
        );
    expect(
      (await host.call(request(BridgeAiAgendaAction.confirm))).confirmed,
      isTrue,
    );
    expect(
      (await host.call(request(BridgeAiAgendaAction.apply))).appliedId,
      'task',
    );
    expect(
      (await host.call(request(BridgeAiAgendaAction.apply))).unknown,
      isTrue,
    );
    expect(data.marks, [('task', at.rfc3339, false)]);
    expect(data.edits, isEmpty);
    expect(updates, 1);
  });
  test('系列经 AgendaService 单笔创建、拆分和取消，回传新 ID 并通知日程更新', () async {
    final backend = _Agenda();
    final api = AgendaService(backend);
    await api.openAccount('demo');
    addTearDown(api.dispose);
    var updates = 0;
    final at = toAgendaTime(agendaTime(DateTime.utc(2027, 6, 14, 9)));
    final content = BridgeAgendaContent(
      kind: BridgeAgendaKind.task,
      title: '阅读',
      allDay: false,
      due: at,
    );
    const rule = 'FREQ=WEEKLY;COUNT=4';
    BridgeAiAgendaRequest request(
      BridgeAgendaEditScope scope, {
      String? id,
      bool cancel = false,
    }) => BridgeAiAgendaRequest(
      action: BridgeAiAgendaAction.apply,
      id: id,
      after: cancel ? null : content,
      series: BridgeAiAgendaSeries(
        scope: scope,
        at: id == null ? null : at,
        rule: rule,
        exdates: [toAgendaTime(agendaTime(DateTime.utc(2027, 6, 21, 9)))],
        summary: '每周一',
        preview: [],
        incomplete: false,
      ),
    );
    AssistantAgendaHost host(int n) => AssistantAgendaHost(
      api,
      AiAgendaTurn(
        session: Object(),
        number: n,
        confirm: (_, _) async => true,
        onReceipt: (_, _) {},
      ),
      () async => true,
      () => updates++,
    );
    final create = host(1);
    final add = request(BridgeAgendaEditScope.all);
    expect((await create.call(add)).appliedId, 'item-1');
    expect(backend.created!.rrule, rule);
    expect(backend.created!.exdates.single.rfc3339, contains('2027-06-21'));
    expect((await create.call(add)).unknown, isTrue);
    expect(
      (await host(2).call(
        request(BridgeAgendaEditScope.thisAndFuture, id: 'item-1'),
      )).appliedId,
      'successor',
    );
    expect(
      (await host(3).call(
        request(BridgeAgendaEditScope.this_, id: 'successor', cancel: true),
      )).appliedId,
      'successor',
    );
    expect(backend.edits, [
      ('item-1', AgendaEditScope.thisAndFuture, at.rfc3339, rule),
      ('successor', AgendaEditScope.thisOccurrence, at.rfc3339, null),
    ]);
    expect(updates, 3);
  });
  test('全权系列预览检查后续周冲突，同系列未移动的发生项也会占用时间', () async {
    final backend = _Agenda();
    final api = AgendaService(backend);
    await api.openAccount('demo');
    addTearDown(api.dispose);
    AgendaContent event(int day) => AgendaContent(
      kind: AgendaKind.event,
      title: '组会',
      allDay: false,
      start: agendaTime(DateTime.utc(2027, 6, day, 9)),
      end: agendaTime(DateTime.utc(2027, 6, day, 10)),
    );
    final original = event(7), other = event(14);
    backend.entries.add(
      AgendaEntry(
        timing: AgendaTiming(
          kind: AgendaTimingKind.period,
          start: other.start,
          end: other.end,
        ),
        local: AgendaOccurrence(
          itemId: 'id',
          recurrenceId: other.start!.rfc3339,
          content: other,
          overridden: false,
        ),
        soon: false,
        completed: false,
        hidden: false,
      ),
    );
    var seen = 0;
    final host = AssistantAgendaHost(
      api,
      AiAgendaTurn(
        session: Object(),
        number: 1,
        confirm: (_, _) async => fail('不能省略系列范围'),
        reviewSeries: (review) async {
          seen += review.conflicts.length;
          return false;
        },
        onReceipt: (_, _) {},
      ),
      () async => true,
      () => fail('核对不写入'),
    );
    for (final create in [true, false]) {
      final reply = await host.call(
        BridgeAiAgendaRequest(
          action: BridgeAiAgendaAction.reviewConflicts,
          id: create ? null : 'id',
          before: create ? null : toAgendaContent(original),
          after: toAgendaContent(create ? original : other),
          series: BridgeAiAgendaSeries(
            scope: create
                ? BridgeAgendaEditScope.all
                : BridgeAgendaEditScope.this_,
            at: create ? null : toAgendaTime(original.start!),
            rule: 'FREQ=WEEKLY',
            exdates: [],
            summary: '合成',
            preview: [
              if (create) toAgendaContent(original),
              toAgendaContent(other),
            ],
            incomplete: false,
          ),
        ),
      );
      expect(reply.confirmed, isFalse);
    }
    expect(seen, 2);
    expect(backend.queries.first.from, '2027-06-07');
    expect(backend.queries.first.to, '2027-06-15');
    expect(backend.edits, isEmpty);
  });
  test('读取系列保留原规则、跳过日与单次覆盖，已删除记录不可编辑', () async {
    final backend = _Agenda();
    final api = AgendaService(backend);
    await api.openAccount('demo');
    addTearDown(api.dispose);
    final host = AssistantAgendaHost(
      api,
      AiAgendaTurn(
        session: Object(),
        number: 1,
        confirm: (_, _) async => false,
        onReceipt: (_, _) {},
      ),
      () async => true,
      () => fail('只读'),
    );
    final first = agendaTime(DateTime.utc(2027, 6, 7, 9));
    final next = agendaTime(DateTime.utc(2027, 6, 14, 9));
    final skip = agendaTime(DateTime.utc(2027, 6, 21, 9));
    AgendaContent task(AgendaTime due) => AgendaContent(
      kind: AgendaKind.task,
      title: '阅读',
      allDay: false,
      due: due,
    );
    AgendaItem series(bool deleted) => AgendaItem(
      id: 'local',
      content: task(first),
      rrule: 'FREQ=WEEKLY',
      exdates: [skip],
      overrides: [
        AgendaOverride(
          recurrenceId: next.rfc3339,
          content: task(agendaTime(DateTime.utc(2027, 6, 14, 10))),
        ),
      ],
      completions: [],
      createdAt: first,
      updatedAt: first,
      deletedAt: deleted ? next : null,
      locallyModified: true,
    );
    Future<BridgeAiAgendaReply> get() => host.call(
      BridgeAiAgendaRequest(action: BridgeAiAgendaAction.get_, id: 'local'),
    );
    backend.stored = series(false);
    final read = (await get()).item;
    expect(read?.rrule, 'FREQ=WEEKLY');
    expect(read!.overrides.single.recurrenceId, next.rfc3339);
    expect(read.exdates.single.rfc3339, skip.rfc3339);
    backend.stored = series(true);
    expect((await get()).item, isNull);
  });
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
