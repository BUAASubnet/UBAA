import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/agent/adapters/agenda_adapter.dart';
import 'package:ubaa_app/src/services/agent/adapters/assignments_adapter.dart';
import 'package:ubaa_app/src/services/agent/adapters/host.dart';
import 'package:ubaa_app/src/services/agent/host_resources.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

class _Backend implements AgendaBackend {
  AgendaItem? row;
  int writes = 0;
  final entries = <AgendaEntry>[];
  @override
  Future<void> deactivate() async {}
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async =>
      AgendaQueryResult(entries: entries, sources: []);
  @override
  Future<AgendaItem?> get(String itemId) async => row;
  @override
  Future<AgendaItem> create(AgendaDraft draft, AgendaTime now) async {
    writes++;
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

FeatureDetail _spoc({bool detail = false}) => FeatureDetail(
  title: '实验',
  presentation: SpocAssignmentPresentation(
    courseId: '课程',
    courseName: '物理',
    assignmentId: '实验编号',
    dueTime: '2026-12-15 19:30:00',
    status: AssignmentSubmissionStatus.unsubmitted,
    statusText: '展示文案',
    isDetail: detail,
    contentPlainText: '外部要求',
    attachment: const SpocAttachment(fileId: '编号', fileName: '实验.pdf'),
  ),
);

void main() {
  late ResourceStore store;
  late _Backend backend;
  late AgentHost host;
  late AgentHostResourceStore resources;
  setUp(() async {
    store = ResourceStore();
    backend = _Backend();
    final service = AgendaService(backend);
    await service.openAccount('甲');
    resources = AgentHostResourceStore();
    host = AgentHost(
      AgentAssignmentsAdapter(store),
      AgentAgendaAdapter(service),
    );
    addTearDown(service.dispose);
    addTearDown(store.dispose);
    addTearDown(resources.close);
  });
  test('作业分别保留来源、状态和北京时间，正文校验课程与作业标识', () async {
    final now = store.currentTimestamp();
    store.spocAssignments.seed(
      FeatureResult.success(details: [_spoc()]),
      updatedAt: now,
    );
    store
        .dynamicSlot<FeatureResult>(
          const JudgeSummariesKey(includeExpired: true),
        )
        .seed(
          FeatureResult.success(
            details: [
              FeatureDetail(
                title: '算法',
                presentation: JudgeAssignmentPresentation(
                  courseId: '课',
                  courseName: '计算机',
                  assignmentId: '编号',
                  dueTime: '2026-12-15T12:00:00Z',
                  totalProblems: 3,
                  submittedCount: 3,
                  status: AssignmentSubmissionStatus.submitted,
                  statusText: '展示文案',
                ),
              ),
            ],
          ),
          updatedAt: now,
        );
    store
        .dynamicSlot<FeatureResult>(const SpocDetailKey('实验编号'))
        .seed(
          FeatureResult.success(details: [_spoc(detail: true)]),
          updatedAt: now,
        );
    final list = (await host.assignments.assignments()).assignments!;
    expect(list.missingSources, isEmpty);
    expect(list.items.first.status, BridgeAgentSubmission.pending);
    expect(list.items.last.source, BridgeAgentSource.judge);
    expect(list.items.last.due, '2026-12-15T20:00:00');
    Future<BridgeAgentReply> detail(String course) => host.assignments.detail(
      BridgeAgentRead(
        kind: BridgeAgentReadKind.assignmentDetail,
        courseId: course,
        assignmentId: '实验编号',
      ),
    );
    expect((await detail('其他')).error, BridgeAgentHostError.staleRef);
    final data = (await detail('课程')).detail!;
    expect(data.body, '外部要求');
    expect(data.attachments, ['实验.pdf']);
  });
  const create = BridgeAgentAgenda(
    action: BridgeAgentAgendaAction.create,
    title: '实验',
    start: '2026-12-15T19:30:00',
  );
  Future<BridgeAgentPrepared> prepare(BridgeAgentAgenda item) async =>
      (await host.agenda.prepare(item, resources)).prepared!;
  Future<BridgeWriteOutcomeKind> submit(BridgeAgentPrepared state) async {
    final call = BridgeAgentHostCall(
      kind: BridgeAgentHostKind.submit,
      agenda: state.agenda,
      hostResourceToken: state.hostResourceToken,
      submitToken: BigInt.one,
    );
    return (await host(call, resources, () async => true)).outcome!.kind;
  }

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
}
