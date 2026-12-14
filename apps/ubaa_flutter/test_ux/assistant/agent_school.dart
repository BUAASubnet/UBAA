import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

typedef _Kind = BridgeAgentReplyKind;

final class AgentSchool {
  final rooms = <String>{};
  final created = <BridgeAgentAgenda>[];
  int renewed = 0;
  BridgeAgentReply reply(BridgeAgentHostCall call) {
    switch (call.kind) {
      case BridgeAgentHostKind.read:
        return read(call);
      case BridgeAgentHostKind.prepare:
        return prepare(call);
      case BridgeAgentHostKind.submit:
        expect(call.submitToken, isNotNull);
        expect(call.hostResourceToken, isNotEmpty);
        if (call.agenda case final agenda?) {
          created.add(agenda);
          return BridgeAgentReply(
            kind: _Kind.submitted,
            outcome: BridgeWriteOutcome(
              kind: BridgeWriteOutcomeKind.verified,
              receipt: BridgeAgentReceipt(
                agendaId: '本机编号${created.length}',
                start: agenda.start,
                end: agenda.end,
              ),
            ),
          );
        }
        final request = call.campusRequest!;
        if (request.space case final space?) {
          expect(rooms.add(space.id), isTrue);
          return BridgeAgentReply(
            kind: _Kind.submitted,
            outcome: BridgeWriteOutcome(
              kind: BridgeWriteOutcomeKind.verified,
              campusReceipt: BridgeCampusReceipt(
                id: '合成订单${rooms.length}',
                start: space.start,
                end: space.end,
              ),
            ),
          );
        }
        renewed++;
        return BridgeAgentReply(
          kind: _Kind.submitted,
          renewalBaseline: request.loan,
          loans: [renewed == 1 ? loan(1, true) : request.loan!],
        );
    }
  }

  BridgeAgentLoan loan(int index, bool changed) => BridgeAgentLoan(
    id: '本机编号$index',
    title: '书$index',
    dueDate: changed ? '2027-01-20 23:59:00' : '2026-12-20 23:59:00',
    renewTimes: changed ? 1 : 0,
    remaining: 1,
    overdue: false,
    route: 'direct',
  );
  BridgeAgentReply read(BridgeAgentHostCall call) {
    if (call.campusRequest case final request?) {
      if (request.kind == BridgeCampusOperation.checkLoan) {
        expect(request.loan?.id, '本机编号2');
        return BridgeAgentReply(kind: _Kind.read, loans: [loan(2, true)]);
      }
      if (request.kind == BridgeCampusOperation.loans)
        return BridgeAgentReply(
          kind: _Kind.read,
          loans: [
            for (final index in [1, 2, 3]) loan(index, false),
          ],
        );
      return BridgeAgentReply(
        kind: _Kind.read,
        spaces: BridgeAgentSpaces(
          missingSources: const [],
          items: [
            if (request.space != null)
              request.space!
            else
              for (final index in [1, 2])
                BridgeAgentSpace(
                  provider: 'beijing',
                  id: '本机编号$index',
                  title: '研讨室$index',
                  campus: '沙河',
                  building: '主楼',
                  start: '2026-12-18T09:00:00',
                  end: '2026-12-18T10:00:00',
                  route: 'direct',
                  eligible: true,
                  status: '可约',
                ),
          ],
        ),
      );
    }
    return switch (call.read!.kind) {
      BridgeAgentReadKind.assignments => const BridgeAgentReply(
        kind: _Kind.read,
        assignments: BridgeAgentAssignments(
          items: [
            BridgeAgentAssignment(
              source: BridgeAgentSource.spoc,
              courseId: '课程编号',
              assignmentId: '本机编号',
              title: '实验作业',
              course: '物理',
              due: '2026-12-16T10:00:00',
              status: BridgeAgentSubmission.pending,
            ),
          ],
          missingSources: [],
          stale: false,
        ),
      ),
      BridgeAgentReadKind.assignmentDetail => const BridgeAgentReply(
        kind: _Kind.read,
        detail: BridgeAgentDetail(body: '完成实验', attachments: [], stale: false),
      ),
      BridgeAgentReadKind.timeline => const BridgeAgentReply(
        kind: _Kind.read,
        timeline: BridgeTimeline(items: [], missingSources: [], stale: false),
      ),
      _ => throw StateError('意外的读取请求'),
    };
  }

  BridgeAgentReply prepare(BridgeAgentHostCall call) {
    BridgeAgentConfirmation confirm(String title) => BridgeAgentConfirmation(
      target: title,
      consequence: '提交$title',
      conflicts: const [],
    );
    BridgeAgentPrepared item(BridgeAgentAgenda agenda) => BridgeAgentPrepared(
      agenda: agenda,
      confirmation: confirm(agenda.title!),
      hostResourceToken: '资源${agenda.title}',
    );
    if (call.campusRequest case final request?) {
      final title = request.space?.title ?? request.loan!.title;
      return BridgeAgentReply(
        kind: _Kind.prepared,
        campusPrepared: BridgeCampusPrepared(
          request: request,
          hostResourceToken: '表单$title',
          confirmation: confirm(title),
        ),
      );
    }
    return BridgeAgentReply(
      kind: _Kind.prepared,
      prepared: call.agenda == null ? null : item(call.agenda!),
      preparedBatch: call.agendaBatch?.map(item).toList(),
    );
  }
}
