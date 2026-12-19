import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/agenda/models.dart';
import 'package:ubaa_app/src/services/agent/adapters/agenda_adapter.dart';
import 'package:ubaa_app/src/services/agent/host_resources.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

const _rule = 'FREQ=WEEKLY;COUNT=4';
AgendaTime _at(int day, [int hour = 0]) =>
    agendaTime(DateTime.utc(2026, 12, day, hour));
AgendaContent _event(int day, [String title = '组会']) => AgendaContent(
  kind: AgendaKind.event,
  title: title,
  allDay: false,
  start: _at(day, 9),
  end: _at(day, 10),
);
AgendaEntry _entry(int day, String id, String title) => AgendaEntry(
  timing: AgendaTiming(
    kind: AgendaTimingKind.period,
    start: _at(day, 9),
    end: _at(day, 10),
  ),
  local: AgendaOccurrence(
    itemId: id,
    recurrenceId: _at(day, 9).rfc3339,
    content: _event(day, title),
    overridden: false,
  ),
  soon: false,
  completed: false,
  hidden: false,
);

class _Calendar implements AgendaBackend {
  final entries = <AgendaEntry>[];
  final queries = <AgendaQuery>[];
  AgendaOverlay? saved;
  bool dropWrite = false;
  AgendaItem? row;
  int writes = 0;
  (AgendaEditScope, String?, String?)? last;
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async {
    queries.add(query);
    return AgendaQueryResult(entries: entries, sources: []);
  }

  @override
  Future<AgendaItem?> get(String itemId) async => row;
  @override
  Future<AgendaItem> create(AgendaDraft draft, AgendaTime now) async {
    writes++;
    return row = AgendaItem(
      id: '系列',
      content: draft.content,
      rrule: draft.rrule,
      exdates: draft.exdates,
      overrides: [],
      completions: [],
      createdAt: now,
      updatedAt: now,
      locallyModified: true,
    );
  }

  @override
  Future<String?> edit(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaContent content,
    String? rrule,
    AgendaTime now,
  ) async {
    last = (scope, at?.rfc3339, rrule);
    writes++;
    final split = scope == AgendaEditScope.thisAndFuture;
    row = AgendaItem(
      id: split ? '后续' : itemId,
      content: content,
      rrule: split ? 'FREQ=WEEKLY;COUNT=3' : rrule,
      exdates: row!.exdates,
      overrides: [],
      completions: [],
      createdAt: now,
      updatedAt: now,
      locallyModified: true,
    );
    return split ? '后续' : null;
  }

  @override
  Future<void> complete(
    String itemId,
    AgendaTime? at,
    bool completed,
    AgendaTime now,
  ) async {
    writes++;
    row = AgendaItem(
      id: itemId,
      content: row!.content,
      rrule: row!.rrule,
      exdates: [],
      overrides: row!.overrides,
      completions: [
        AgendaCompletion(recurrenceId: _at(8, 9).rfc3339, completedAt: now),
        AgendaCompletion(
          recurrenceId: at!.rfc3339,
          completedAt: completed ? now : null,
        ),
      ],
      createdAt: row!.createdAt,
      updatedAt: now,
      locallyModified: true,
    );
  }

  @override
  Future<void> delete(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaTime now,
  ) async {
    last = (scope, at?.rfc3339, null);
    writes++;
    row = scope == AgendaEditScope.all
        ? null
        : AgendaItem(
            id: itemId,
            content: row!.content,
            rrule: row!.rrule,
            exdates: [...row!.exdates, at!],
            overrides: [],
            completions: [],
            createdAt: now,
            updatedAt: now,
            locallyModified: true,
          );
  }

  @override
  Future<AgendaOverlay?> overlay(SchoolAgendaKey key) async => saved;
  @override
  Future<void> setOverlay(AgendaOverlayDraft value, AgendaTime now) async {
    writes++;
    if (!dropWrite) {
      saved = AgendaOverlay(
        value: value,
        updatedAt: now,
        locallyModified: true,
      );
    }
  }

  @override
  Future<void> clearOverlay(SchoolAgendaKey key, AgendaTime now) async {
    writes++;
    saved = null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不应调用 ${invocation.memberName}');
}

BridgeAgendaReview _review({
  required BridgeAgendaFact target,
  required List<BridgeAgendaFact> rows,
  required List<BridgeAgendaFact> created,
}) => BridgeAgendaReview(
  matches: [
    for (final row in rows)
      if (row.title == target.title &&
          row.start == target.start &&
          row.end == target.end)
        row.id!,
  ],
  conflicts: [
    for (final row in rows)
      if (!row.inactive &&
          row.start.compareTo(target.end!) < 0 &&
          row.end!.compareTo(target.start) > 0)
        row.title,
  ],
);

void main() {
  late _Calendar backend;
  late AgentAgendaAdapter adapter;
  late AgentHostResourceStore resources;
  late int changes;
  setUp(() async {
    backend = _Calendar();
    final service = AgendaService(backend);
    await service.openAccount('测试');
    resources = AgentHostResourceStore();
    changes = 0;
    adapter = AgentAgendaAdapter(
      service,
      changed: () => changes++,
      review: _review,
      preview: ({previous, required draft, required scope, at}) async {
        expect(draft.rrule, _rule);
        if (previous != null) {
          expect(previous.exdates.single.rfc3339, _at(22, 9).rfc3339);
          expect(at!.rfc3339, _at(15, 9).rfc3339);
          expect(scope, BridgeAgendaEditScope.thisAndFuture);
        }
        return BridgeAgendaPreview(
          occurrences: [draft.content, toAgendaContent(_event(29))],
          incomplete: false,
          rule: previous == null ? _rule : 'FREQ=WEEKLY;COUNT=3',
        );
      },
    );
    addTearDown(service.dispose);
    addTearDown(resources.close);
  });
  Future<BridgeAgentPrepared> prepare(BridgeAgentAgenda request) async =>
      (await adapter.prepare(request, resources, () async => true)).prepared!;
  Future<BridgeWriteOutcome> submit(BridgeAgentPrepared prepared) async =>
      (await adapter.submit(
        BridgeAgentHostCall(
          kind: BridgeAgentHostKind.submit,
          agenda: prepared.agenda,
          hostResourceToken: prepared.hostResourceToken,
        ),
        resources,
        () async => true,
      )).outcome!;

  test('全天创建和编辑保留零点边界，跨日改期拒绝后不交付，删除只交付一次', () async {
    final item = await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.create,
        title: '假期',
        start: '2026-12-15T00:00:00',
        end: '2026-12-17T00:00:00',
        allDay: true,
      ),
    );
    expect(item.confirmation.target, contains('全天'));
    expect(backend.queries.last.to, '2026-12-17');
    expect((await submit(item)).kind, BridgeWriteOutcomeKind.verified);
    final edit = await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.update,
        id: '系列',
        title: '休假',
      ),
    );
    expect((await submit(edit)).kind, BridgeWriteOutcomeKind.verified);
    expect(backend.row!.content.allDay, isTrue);
    await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.update,
        id: '系列',
        start: '2026-12-15T23:00:00',
        end: '2026-12-16T01:00:00',
        allDay: false,
      ),
    );
    expect(
      (backend.queries.last.from, backend.queries.last.to),
      ('2026-12-15', '2026-12-17'),
    );
    resources.close();
    expect(backend.writes, 2);
    resources = AgentHostResourceStore();
    final remove = await prepare(
      const BridgeAgentAgenda(action: BridgeAgentAgendaAction.delete, id: '系列'),
    );
    expect((await submit(remove)).kind, BridgeWriteOutcomeKind.verified);
    expect(changes, 3);
  });

  test('同批日程首周不重叠，后续周冲突在两项确认中均可见', () async {
    final reply = await adapter.prepareBatch(
      const [
        BridgeAgentAgenda(
          action: BridgeAgentAgendaAction.create,
          title: '组会',
          start: '2026-12-08T09:00:00',
          end: '2026-12-08T10:00:00',
          rrule: _rule,
        ),
        BridgeAgentAgenda(
          action: BridgeAgentAgendaAction.create,
          title: '答辩',
          start: '2026-12-29T09:30:00',
          end: '2026-12-29T10:30:00',
        ),
      ],
      resources,
      () async => true,
    );
    for (final item in reply.preparedBatch!) {
      expect(item.confirmation.conflicts.join(), contains('2026-12-29'));
    }
    expect(backend.writes, 0);
  });

  test('创建系列检查后续周，拆分传原规则和跳过日，取消只排除本次', () async {
    backend.entries.add(_entry(29, '其他', '后续周考试'));
    final create = await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.create,
        title: '组会',
        start: '2026-12-08T09:00:00',
        end: '2026-12-08T10:00:00',
        rrule: _rule,
      ),
    );
    expect(create.confirmation.conflicts, contains('后续周考试'));
    expect((await submit(create)).kind, BridgeWriteOutcomeKind.verified);
    expect(backend.row!.rrule, _rule);
    await backend.create(
      AgendaDraft(content: _event(8), rrule: _rule, exdates: [_at(22, 9)]),
      _at(1),
    );
    final edit = await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.update,
        id: '系列',
        occurrenceStart: '2026-12-15T09:00:00',
        scope: 'this_and_future',
        title: '改名',
      ),
    );
    expect(edit.confirmation.consequence, contains('本次及以后'));
    expect((await submit(edit)).receipt!.agendaId, '后续');
    expect(backend.last, (
      AgendaEditScope.thisAndFuture,
      _at(15, 9).rfc3339,
      _rule,
    ));
    final remove = await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.delete,
        id: '后续',
        occurrenceStart: '2026-12-15T09:00:00',
        scope: 'this',
      ),
    );
    expect((await submit(remove)).kind, BridgeWriteOutcomeKind.verified);
    expect(backend.last, (
      AgendaEditScope.thisOccurrence,
      _at(15, 9).rfc3339,
      null,
    ));
    expect(backend.row!.exdates, hasLength(2));
    expect(changes, 3);
  });

  test('移动单次不排除同系列其他发生项，选中跳过日不可写', () async {
    await backend.create(
      AgendaDraft(content: _event(8), rrule: _rule, exdates: [_at(22, 9)]),
      _at(1),
    );
    backend.entries.addAll([_entry(8, '系列', '原项'), _entry(15, '系列', '其他周')]);
    final edit = await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.update,
        id: '系列',
        occurrenceStart: '2026-12-08T09:00:00',
        scope: 'this',
        start: '2026-12-15T09:00:00',
        end: '2026-12-15T10:00:00',
      ),
    );
    expect(edit.confirmation.conflicts, contains('其他周'));
    final invalid = await adapter.prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.delete,
        id: '系列',
        scope: 'this',
        occurrenceStart: '2026-12-22T09:00:00',
      ),
      resources,
      () async => true,
    );
    expect(invalid.error, BridgeAgentHostError.ineligible);
    expect(changes, 0);
  });

  test('恢复改期后的重复待办使用原始发生时间，其他周的完成标记不影响回查', () async {
    AgendaContent task(int day) => AgendaContent(
      kind: AgendaKind.task,
      title: '实验',
      due: _at(day, 9),
      allDay: false,
    );
    backend.row = AgendaItem(
      id: '系列',
      content: task(8),
      rrule: _rule,
      exdates: [],
      overrides: [
        AgendaOverride(recurrenceId: _at(15, 9).rfc3339, content: task(16)),
      ],
      completions: [
        AgendaCompletion(
          recurrenceId: _at(15, 9).rfc3339,
          completedAt: _at(15, 10),
        ),
      ],
      createdAt: _at(1),
      updatedAt: _at(15, 10),
      locallyModified: true,
    );
    final state = await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.setCompletion,
        id: '系列',
        occurrenceStart: '2026-12-15T09:00:00',
        completed: false,
      ),
    );
    expect(state.confirmation.target, contains('2026-12-16'));
    final result = await submit(state);
    expect(result.kind, BridgeWriteOutcomeKind.verified);
    expect(result.receipt!.occurrenceStart, '2026-12-15T09:00:00');
    expect((backend.writes, changes), (1, 1));
    expect(backend.last, isNull);
  });

  test('本地完成和恢复均保留隐藏及备注，读回不符返回未知，清除覆盖后恢复学校状态', () async {
    BridgeAgentAgenda mark({
      bool? done,
      bool? hidden,
      String? note,
      bool clear = false,
    }) => BridgeAgentAgenda(
      action: clear
          ? BridgeAgentAgendaAction.clearOverlay
          : BridgeAgentAgendaAction.setOverlay,
      schoolSource: 'spoc',
      id: '作业键',
      title: '数学实验',
      completed: done,
      hidden: hidden,
      note: note,
    );
    final first = await prepare(mark(hidden: true, note: '留存'));
    expect(first.confirmation.consequence, contains('仅更改本机状态，不影响学校系统'));
    expect(backend.writes, 0);
    await submit(first);
    for (final done in [true, false]) {
      expect(
        (await submit(await prepare(mark(done: done)))).kind,
        BridgeWriteOutcomeKind.verified,
      );
      final value = backend.saved!.value;
      expect(
        (
          value.hidden,
          value.note,
          value.completionOverride,
          value.completedAt != null,
        ),
        (true, '留存', true, done),
      );
    }
    backend.dropWrite = true;
    expect(
      (await submit(await prepare(mark(done: true)))).kind,
      BridgeWriteOutcomeKind.unknown,
    );
    expect(
      (await submit(await prepare(mark(clear: true)))).kind,
      BridgeWriteOutcomeKind.verified,
    );
    expect(backend.saved, isNull);
    expect(changes, 5);
  });
}
