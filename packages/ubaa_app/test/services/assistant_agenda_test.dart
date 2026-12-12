import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/agenda/models.dart';
import 'package:ubaa_app/src/services/assistant_agenda_host.dart';
import 'package:ubaa_app/src/services/assistant_campus.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

class _Agenda implements AgendaBackend {
  final drafts = <AgendaContent>[];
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
  test('本机计划标识和覆盖状态保留，按选择逐项交付并刷新，重复时段不重放', () async {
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
        selection: (cardId: card.studyId!, numbers: [1, 2]),
        confirm: (_, _) async => true,
        onReceipt: (_, _) {},
      ),
      () async => true,
      () => changes++,
    );
    Future<BridgeAiAgendaReply> apply(int day) => host.call(
      BridgeAiAgendaRequest(
        action: BridgeAiAgendaAction.apply,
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
