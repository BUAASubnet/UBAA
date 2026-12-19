import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/bridge_exceptions.dart';
import 'package:ubaa_app/src/services/agent/adapters/agenda_adapter.dart';
import 'package:ubaa_app/src/services/agent/adapters/host.dart';
import 'package:ubaa_app/src/services/agent/host_resources.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

class _Backend implements AgendaBackend {
  Object? failure;
  Object? writeFailure;
  AgendaItem? row;
  int writes = 0;
  final entries = <AgendaEntry>[];
  @override
  Future<void> deactivate() async {}
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async {
    if (failure case final error?) throw error;
    return AgendaQueryResult(entries: entries, sources: []);
  }

  @override
  Future<AgendaItem?> get(String itemId) async => row;
  @override
  Future<AgendaItem> create(AgendaDraft draft, AgendaTime now) async {
    writes++;
    if (writeFailure case final error?) throw error;
    return row = AgendaItem(
      id: '本机事项',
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
  Future<String?> edit(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaContent content,
    String? rrule,
    AgendaTime now,
  ) async {
    await create(AgendaDraft(content: content, exdates: []), now);
    return null;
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
      exdates: [],
      overrides: [],
      completions: [
        AgendaCompletion(
          recurrenceId: '单次',
          completedAt: completed ? now : null,
        ),
      ],
      createdAt: now,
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
    writes++;
    row = null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Backend backend;
  late AgentHost host;
  late AgentHostResourceStore resources;
  setUp(() async {
    backend = _Backend();
    final service = AgendaService(backend);
    await service.openAccount('甲');
    resources = AgentHostResourceStore();
    host = AgentHost(
      AgentAgendaAdapter(
        service,
        review: ({required target, required rows, required created}) =>
            BridgeAgendaReview(
              matches: [
                if (rows.length == 1 &&
                    rows.single.id != null &&
                    created.isEmpty)
                  rows.single.id!,
              ],
              conflicts: [if (rows.isNotEmpty && created.isEmpty) '已占用'],
            ),
      ),
    );
    addTearDown(service.dispose);
    addTearDown(resources.close);
  });
  const create = BridgeAgentAgenda(
    action: BridgeAgentAgendaAction.create,
    title: '实验',
    start: '2026-12-15T19:30:00',
  );
  Future<BridgeAgentPrepared> prepare(BridgeAgentAgenda item) async =>
      (await host.agenda.prepare(item, resources, () async => true)).prepared!;
  Future<BridgeWriteOutcomeKind> submit(BridgeAgentPrepared state) async {
    final call = BridgeAgentHostCall(
      kind: BridgeAgentHostKind.submit,
      agenda: state.agenda,
      hostResourceToken: state.hostResourceToken,
    );
    return (await host(call, resources, () async => true)).outcome!.kind;
  }

  const preparation = BridgeAgentHostCall(
    kind: BridgeAgentHostKind.prepare,
    agenda: create,
  );
  for (final (code, expected) in [
    (UbaaErrorCode.authenticationRequired, BridgeAgentHostError.authRequired),
    (UbaaErrorCode.businessUnavailable, BridgeAgentHostError.unavailable),
  ]) {
    test('准备将 $code 转成局部错误，提交返回未知', () async {
      final state = await prepare(create);
      backend.failure = UiError(code: code, title: '测试', message: '不可用');
      final result = await host(preparation, resources, () async => true);
      expect(result.error, expected);
      expect(result.kind, BridgeAgentReplyKind.prepared);
      backend.writeFailure = backend.failure;
      backend.failure = null;
      expect(await submit(state), BridgeWriteOutcomeKind.unknown);
      expect(await submit(state), BridgeWriteOutcomeKind.rejected);
      expect(backend.writes, 1);
    });
  }
  test('验证码请求触发重认证，账号不匹配不触发重认证', () async {
    for (final mismatch in [false, true]) {
      backend.failure = BackendException(
        UbaaErrorCode.authenticationRequired,
        captchaRequired: true,
        accountMismatch: mismatch,
      );
      final reply = await host(preparation, resources, () async => true);
      expect(
        reply.error,
        mismatch
            ? BridgeAgentHostError.unavailable
            : BridgeAgentHostError.authRequired,
      );
    }
  });
  test('宿主保留编程错误', () async {
    backend.failure = StateError('测试');
    await expectLater(
      host(preparation, resources, () async => true),
      throwsStateError,
    );
  });
  test('先准备后提交，逐次读回核实，已消费资源不能重放', () async {
    final state = await prepare(create);
    expect(backend.writes, 0);
    expect(await submit(state), BridgeWriteOutcomeKind.verified);
    expect(await submit(state), BridgeWriteOutcomeKind.rejected);
    for (final item in const [
      BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.update,
        id: '本机事项',
        title: '实验二',
      ),
      BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.setCompletion,
        id: '本机事项',
        completed: true,
      ),
      BridgeAgentAgenda(action: BridgeAgentAgendaAction.delete, id: '本机事项'),
    ]) {
      expect(
        await submit(await prepare(item)),
        BridgeWriteOutcomeKind.verified,
      );
    }
    expect(backend.writes, 4);
  });
  test('确认期间原事项被改名，不得覆盖其他编辑', () async {
    await submit(await prepare(create));
    final state = await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.update,
        id: '本机事项',
        title: '新标题',
      ),
    );
    expect(state.confirmation.target, contains('实验'));
    expect(state.confirmation.target, contains('新标题'));
    final old = backend.row!;
    await backend.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.task,
          title: '其他编辑',
          due: old.content.due,
          allDay: false,
        ),
        exdates: [],
      ),
      old.updatedAt,
    );
    expect(await submit(state), BridgeWriteOutcomeKind.rejected);
    expect(backend.row!.content.title, '其他编辑');
  });
  test('确认期间只改备注且版本时间相同，仍需重新确认', () async {
    await submit(await prepare(create));
    final state = await prepare(
      const BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.update,
        id: '本机事项',
        title: '改名',
      ),
    );
    final old = backend.row!;
    await backend.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.task,
          title: old.content.title,
          due: old.content.due,
          notes: '补充说明',
          allDay: false,
        ),
        exdates: [],
      ),
      old.updatedAt,
    );
    expect(await submit(state), BridgeWriteOutcomeKind.rejected);
    expect(backend.row!.content.notes, '补充说明');
    expect(backend.writes, 2);
  });
  test('确认期间冲突变化，必须重新准备', () async {
    final state = await prepare(create);
    backend.entries.add(
      AgendaEntry(
        timing: AgendaTiming(
          kind: AgendaTimingKind.period,
          start: agendaTime(DateTime.utc(2026, 12, 15, 19)),
          end: agendaTime(DateTime.utc(2026, 12, 15, 20)),
        ),
        soon: false,
        completed: false,
        hidden: false,
      ),
    );
    expect(await submit(state), BridgeWriteOutcomeKind.rejected);
    expect(backend.writes, 0);
  });

  test('批量准备不写入，提交逐条消费不同资源并传回已核实的同批事项', () async {
    const batch = [
      BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.create,
        title: '组会',
        start: '2026-12-15T09:00:00',
        end: '2026-12-15T10:00:00',
      ),
      BridgeAgentAgenda(
        action: BridgeAgentAgendaAction.create,
        title: '讨论',
        start: '2026-12-15T09:30:00',
        end: '2026-12-15T10:30:00',
      ),
    ];
    final reply = await host(
      const BridgeAgentHostCall(
        kind: BridgeAgentHostKind.prepare,
        agendaBatch: batch,
      ),
      resources,
      () async => true,
    );
    final items = reply.preparedBatch!;
    expect(backend.writes, 0);
    expect(items.first.hostResourceToken, isNot(items.last.hostResourceToken));
    expect(await submit(items.first), BridgeWriteOutcomeKind.verified);
    final row = backend.row!;
    backend.entries.add(
      AgendaEntry(
        timing: AgendaTiming(
          kind: AgendaTimingKind.period,
          start: row.content.start,
          end: row.content.end,
        ),
        local: AgendaOccurrence(
          itemId: row.id,
          recurrenceId: '单次',
          content: row.content,
          overridden: false,
        ),
        soon: false,
        completed: false,
        hidden: false,
      ),
    );
    expect(await submit(items.last), BridgeWriteOutcomeKind.verified);
    expect(backend.writes, 2);
  });
}
