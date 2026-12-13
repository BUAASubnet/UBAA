import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../assistant_agenda_host.dart';
import '../assistant_campus.dart';
import '../assistant_memories.dart';
import '../../store/resource_store.dart';
import '../assistant_probe.dart';

/// 只借用当前暂停步骤的账号和日程服务，不从模型参数重建排期。
final class TaskPlanning {
  const TaskPlanning(
    this.active,
    this.tools,
    this.campus,
    this.store,
    this.current,
    this.service,
  );
  final ActiveAssistantTurn active;
  final AiService service;
  final AiTurnTools tools;
  final AssistantCampus? campus;
  final ResourceStore store;
  final bool Function() current;
  Future<BridgeTaskReply> runPlanner(
    BridgeTaskNeed need,
    Future<BridgeTaskAccess> Function() access,
    Future<bool> Function(AiTaskEvent Function(void Function(bool)) build) ask,
    AiCampus? area,
  ) async {
    final agenda = tools.agenda!;
    final calendar = store.agendaService!;
    final generation = calendar.accountGeneration;
    final account = active.binding.account.id;
    bool bound() =>
        current() &&
        identical(store.agendaService, calendar) &&
        calendar.accountId == account &&
        calendar.accountGeneration == generation;
    Future<bool> valid() async {
      if (!bound()) return false;
      try {
        await access();
        return bound();
      } on Object {
        return false;
      }
    }

    if (need.kind == BridgeTaskNeedKind.study ||
        need.kind == BridgeTaskNeedKind.overview ||
        need.kind == BridgeTaskNeedKind.classrooms) {
      if (campus == null) throw const AiException('当前账号无法读取校园安排。');
      await campus!.bind(active.turn, account, area, valid, bound);
    }
    final host = AssistantAgendaHost(
      calendar,
      _inline(agenda, ask),
      valid,
      () {
        if (bound()) store.notifyAgendaChanged();
      },
      store: store,
      onEvent: tools.onEvent,
      refresh: (current: bound, authorize: valid),
    );
    final rights = await access();
    if (need.kind == BridgeTaskNeedKind.study && rights.memory) {
      final db = service.memories;
      if (db is AccountMemories)
        await db.forStudy(
          (handle) => active.turn.bindStudyLabels(memories: handle),
        );
    }
    final result = await active.turn.runTaskPlan(
      ticket: need.ticket,
      access: await access(),
      number: BigInt.from(agenda.number),
      host: host.call,
      review: (card) async {
        if (!await valid()) return false;
        final list = [
          for (final item in card.rows)
            [item.title, item.timing, ?item.location].join(' · '),
        ].join('\n');
        final ok = await ask(
          (reply) => AiTaskApproval(
            '添加 ${card.rows.length} 项复习日程',
            '$list\n按北京时间写入本机日程，开启同步后会同步到云盘。',
            reply,
          ),
        );
        return ok && await valid();
      },
    );
    if (await valid()) {
      if (result.card case final card?) tools.onCard(projectAiCard(card));
      if (result.receipt case final receipt?) {
        final status = AiTaskLocalStatus.values.byName(receipt.status.name);
        tools.onEvent?.call(
          AiActivity.agenda,
          AiPhase.values.byName(status.name),
        );
        tools.onCard(
          AiToolCard(
            title: '日程回执',
            range: '',
            rows: const [],
            coverage: const [],
            status: status,
            unknown: status == AiTaskLocalStatus.unknown,
            note: receipt.message,
          ),
        );
      }
    }
    return const BridgeTaskReply(kind: BridgeTaskReplyKind.local, reads: []);
  }

  AiAgendaTurn _inline(
    AiAgendaTurn turn,
    Future<bool> Function(AiTaskEvent Function(void Function(bool))) ask,
  ) => AiAgendaTurn(
    session: turn.session,
    number: turn.number,
    onReceipt: turn.onReceipt,
    confirm: (before, after) =>
        ask((reply) => AiTaskAgendaReview(before, after, reply)),
    review: (before, after, conflicts, incomplete) => ask(
      (reply) => AiTaskAgendaReview(
        before,
        after,
        reply,
        check: (conflicts: conflicts, incomplete: incomplete),
      ),
    ),
    reviewTask: (task, completed, school) => ask(
      (reply) => AiTaskAgendaReview(
        task,
        null,
        reply,
        mark: (completed: completed, school: school),
      ),
    ),
    reviewSeries: (review) => ask(
      (reply) => AiTaskAgendaReview(
        review.before,
        review.after,
        reply,
        series: review.summary,
        check: (conflicts: review.conflicts, incomplete: review.incomplete),
      ),
    ),
  );
}
