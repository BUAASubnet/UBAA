import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/agent/adapters/agenda_adapter.dart';
import 'package:ubaa_app/src/services/agent/adapters/domain_host.dart';
import 'package:ubaa_app/src/services/agent/adapters/host.dart';
import 'package:ubaa_app/src/services/agent/host_resources.dart';
import 'package:ubaa_app/src/services/agent/runner.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import '../business_fixture.dart';

class _Agenda extends Fake implements AgendaBackend {}

class _Session implements BridgeAgentSession {
  final replies = <BridgeAgentReply>[];
  BigInt? cancelled;
  @override
  Future<void> cancelTurn({required BigInt turnId}) async {
    cancelled = turnId;
  }

  @override
  Future<bool> replyInteraction({
    required BridgeAgentTicket ticket,
    required BridgeAgentReply reply,
  }) async {
    replies.add(reply);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('扫描件目标缺失只使本次工具不可用，同轮继续交付正文和结束事件', () async {
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(client: client, accountId: client.accountId)
      ..accountScopeSnapshot = const AccountScope(
        academic: StudentKind.undergraduate,
        detectedCampus: CampusArea.beijing,
      );
    addTearDown(client.dispose);
    addTearDown(store.dispose);
    final host = AgentHost(
      AgentAgendaAdapter(AgendaService(_Agenda())),
      domains: AgentDomainHost(
        store,
        client,
        HandoffWrites(),
        AiBusinessInteraction(
          choose: (_) async => null,
          confirm: (_, _) async => false,
        ),
        null,
        () => client.accountId,
      ),
    );
    final session = _Session();
    final events = <BridgeAgentEvent>[];
    final runner = AgentTurnRunner(
      session,
      valid: () async => true,
      onEvent: events.add,
      interact: (_, _) async => fail('无需交互'),
      host: host.call,
    );
    final id = BigInt.one;
    await runner.run(
      () => Stream.fromIterable([
        BridgeAgentEvent(
          turnId: id,
          kind: BridgeAgentEventKind.need,
          need: BridgeAgentNeed(
            ticket: BridgeAgentTicket(
              turnId: id,
              ticketId: id,
              authGeneration: id,
            ),
            kind: BridgeAgentNeedKind.hostCall,
            confirmations: const [],
            call: const BridgeAgentHostCall(
              kind: BridgeAgentHostKind.prepare,
              files: BridgeFilesRequest(
                action: BridgeFilesAction.deleteScan,
                scope: BridgeFilesScope.cloudPrint,
              ),
            ),
          ),
        ),
        BridgeAgentEvent(
          turnId: id,
          kind: BridgeAgentEventKind.textDelta,
          text: '其他结果',
        ),
        BridgeAgentEvent(turnId: id, kind: BridgeAgentEventKind.finished),
      ]),
    );

    expect(session.replies.single.error, BridgeAgentHostError.unavailable);
    expect(session.cancelled, isNull);
    expect(events.first.text, '其他结果');
    expect(events.last.kind, BridgeAgentEventKind.finished);
  });
  test('页面操作期间接收方变更，销毁资源且不回传结果', () async {
    final session = _Session();
    var current = true, released = false;
    final runner = AgentTurnRunner(
      session,
      valid: () async => current,
      onEvent: (_) {},
      interact: (_, _) async => fail('不应询问用户'),
      host: (call, resources, valid) async {
        resources.put(
          '临时资源',
          dispose: () {
            released = true;
          },
        );
        current = false;
        return const BridgeAgentReply(
          kind: BridgeAgentReplyKind.appAction,
          error: BridgeAgentHostError.unavailable,
        );
      },
    );
    final id = BigInt.one;
    await runner.run(
      () => Stream.value(
        BridgeAgentEvent(
          turnId: id,
          kind: BridgeAgentEventKind.need,
          need: BridgeAgentNeed(
            ticket: BridgeAgentTicket(
              turnId: id,
              ticketId: id,
              authGeneration: id,
            ),
            kind: BridgeAgentNeedKind.hostCall,
            confirmations: const [],
            call: const BridgeAgentHostCall(
              kind: BridgeAgentHostKind.appAction,
              app: BridgeAppRequest(
                action: BridgeAppAction.openPage,
                page: 'agenda',
              ),
            ),
          ),
        ),
      ),
    );
    expect(session.cancelled, id);
    expect(session.replies, isEmpty);
    expect(released, isTrue);
  });
  test('临时资源只能领取一次，取消释放剩余资源', () {
    final resources = AgentHostResourceStore();
    var released = 0;
    final token = resources.put('准备状态');
    expect(resources.take<String>(token), '准备状态');
    expect(resources.take<String>(token), isNull);
    resources.put('文件', dispose: () => released++);
    resources.close();
    resources.close();
    expect(released, 1);
  });
  test('进度、正文、重置和结束只核对轮次，确认回传原票据', () async {
    var checks = 0, events = 0;
    final session = _Session();
    final runner = AgentTurnRunner(
      session,
      valid: () async {
        checks++;
        return true;
      },
      onEvent: (_) => events++,
      interact: (need, resources) async => const BridgeAgentReply(
        kind: BridgeAgentReplyKind.confirm,
        approved: true,
      ),
      host: (_, _, _) async => fail('不应调用宿主'),
    );
    final id = BigInt.one;
    await runner.run(
      () => Stream.fromIterable([
        for (var index = 0; index < 100; index++) ...[
          BridgeAgentEvent(turnId: id, kind: BridgeAgentEventKind.progress),
          BridgeAgentEvent(
            turnId: id,
            kind: BridgeAgentEventKind.textDelta,
            text: '字',
          ),
        ],
        BridgeAgentEvent(
          turnId: BigInt.two,
          kind: BridgeAgentEventKind.textDelta,
        ),
        BridgeAgentEvent(turnId: id, kind: BridgeAgentEventKind.textReset),
        BridgeAgentEvent(
          turnId: id,
          kind: BridgeAgentEventKind.need,
          need: BridgeAgentNeed(
            ticket: BridgeAgentTicket(
              turnId: id,
              ticketId: id,
              authGeneration: id,
            ),
            kind: BridgeAgentNeedKind.confirm,
            confirmations: const [],
          ),
        ),
        BridgeAgentEvent(turnId: id, kind: BridgeAgentEventKind.finished),
      ]),
    );
    expect(checks, 2);
    expect(events, 202);
    expect(session.replies.single.approved, isTrue);
  });
}
