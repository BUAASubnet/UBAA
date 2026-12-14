import 'package:ubaa_bindings/ubaa_bindings.dart';

import 'assistant_agenda_fakes.dart';

const taskFinished = BridgeTaskEvent(
  kind: BridgeTaskEventKind.finished,
  phase: BridgeTaskPhase.finished,
  finished: BridgeTaskFinished(
    stop: BridgeTaskStop.finished,
    historySaved: false,
  ),
);

BridgeTaskEvent taskNeed(BridgeTaskNeedKind kind, int serial) =>
    BridgeTaskEvent(
      kind: BridgeTaskEventKind.need,
      phase: kind == BridgeTaskNeedKind.authentication
          ? BridgeTaskPhase.authentication
          : BridgeTaskPhase.user,
      need: BridgeTaskNeed(
        kind: kind,
        ticket: BridgeTaskTicket(task: BigInt.from(81), serial: serial),
        requiredCategories: const [],
        reads: kind == BridgeTaskNeedKind.reads
            ? const [BridgeTaskRead(id: 9, kind: BridgeTaskReadKind.exams)]
            : const [],
        category: kind == BridgeTaskNeedKind.permission
            ? BridgeTaskCategory.loans
            : null,
        choices: kind == BridgeTaskNeedKind.selection ? const ['b'] : const [],
        action: kind == BridgeTaskNeedKind.confirmation
            ? const BridgeTaskAction(
                kind: BridgeTaskActionKind.renew,
                reference: 'b',
                targets: [],
              )
            : null,
      ),
    );

const taskCards = BridgeTaskEvent(
  kind: BridgeTaskEventKind.card,
  phase: BridgeTaskPhase.running,
  delivery: BridgeTaskDelivery(
    cards: [
      BridgeTaskCard(
        queryId: 9,
        resolvedRoute: BridgeConnectionMode.direct,
        kind: BridgeTaskReadKind.loans,
        coverage: BridgeTaskCoverage.complete,
        sources: [],
        fetchedAtMs: 123,
        rows: [
          BridgeTaskRow(
            title: '合成图书',
            reference: 'b',
            notArranged: false,
            remaining: 1,
          ),
        ],
      ),
    ],
    summary: BridgeTaskSummary(loans: [], venues: []),
  ),
);

final class FakeTaskTurn extends FakeAssistantTurn {
  final segments = <List<BridgeTaskEvent>>[];
  final entries = <bool>[];
  final repliesSent = <BridgeTaskReply>[];
  final tickets = <int>[];
  final accessLog = <BridgeTaskAccess>[];
  BridgeTaskReadKind query = BridgeTaskReadKind.loans;
  int calendars = 0;
  final keys = <BridgeAiHistoryCardKey>[];
  @override
  Future<BridgeTaskRead> historyCardQuery({
    required BridgeAiConversation conversation,
    required BridgeTaskAccess access,
    required BridgeAiHistoryCardKey key,
  }) async {
    keys.add(key);
    accessLog.add(access);
    return BridgeTaskRead(id: 0, kind: query);
  }

  @override
  Future<BridgeTaskCard> refreshHistoryCalendar({
    required BridgeAiConversation conversation,
    required BridgeTaskAccess access,
    required BridgeAiHistoryCardKey key,
  }) async {
    calendars++;
    keys.add(key);
    accessLog.add(access);
    return BridgeTaskCard(
      queryId: 0,
      kind: query,
      fetchedAtMs: 456,
      coverage: BridgeTaskCoverage.partial,
      sources: const [],
      rows: const [
        BridgeTaskRow(title: '合成考试', reference: '非业务引用', notArranged: true),
      ],
    );
  }

  BridgeAiTurn? previous;
  final calendarTickets = <int>[];
  @override
  Future<void> readTaskCalendar({
    required BridgeTaskTicket ticket,
    required BridgeTaskAccess access,
  }) async {
    calendarTickets.add(ticket.serial);
  }

  Stream<BridgeTaskEvent> _next(BridgeTaskAccess access) {
    accessLog.add(access);
    return Stream.fromIterable(segments.removeAt(0));
  }

  @override
  Stream<BridgeTaskEvent> startTask({
    BridgeTaskEntry? entry,
    required BridgeAiConversation conversation,
    required BridgeTaskAccess access,
    required String prompt,
    required bool readOnly,
  }) {
    entries.add(readOnly);
    return _next(access);
  }

  @override
  Stream<BridgeTaskEvent> resumeTask({
    required BridgeTaskTicket ticket,
    required BridgeTaskReply reply,
    required BridgeTaskAccess access,
  }) {
    tickets.add(ticket.serial);
    repliesSent.add(reply);
    return _next(access);
  }

  @override
  Future<bool> taskCurrent({
    required BridgeTaskTicket ticket,
    required BridgeTaskAccess access,
  }) async => !cancelled;

  @override
  bool supersedeTask() => !cancelled;

  @override
  Stream<BridgeTaskEvent> handoffTask({
    required BridgeAiTurn previous,
    required BridgeTaskTicket ticket,
    required BridgeTaskAccess access,
  }) {
    this.previous = previous;
    tickets.add(ticket.serial);
    return _next(access);
  }
}
