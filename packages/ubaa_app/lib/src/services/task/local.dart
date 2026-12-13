part of 'session.dart';

extension _LocalTask on AssistantTask {
  Future<BridgeTaskReply> _local(BridgeTaskNeed need) async {
    Future<bool> valid() async {
      try {
        final access = await _access(need);
        return await active.turn.taskCurrent(
              ticket: need.ticket,
              access: access,
            ) &&
            current &&
            identical(_waiting, need);
      } on Object {
        return false;
      }
    }

    if (need.kind == BridgeTaskNeedKind.memory ||
        need.kind == BridgeTaskNeedKind.guide) {
      final local = PersonalTask(
        owner.service,
        tools,
        profile,
        _ask,
        () => current,
      );
      return local.run(need, valid);
    }
    if (need.kind == BridgeTaskNeedKind.records) {
      final rows = await _showRecords(need.records!, valid);
      return BridgeTaskReply(
        kind: BridgeTaskReplyKind.local,
        reads: const [],
        recordResults: rows,
      );
    }
    return BridgeTaskReply(
      kind: BridgeTaskReplyKind.local,
      reads: const [],
      localStatus: await _business(need, valid),
    );
  }

  Future<List<BridgeTaskRecordResult>> _showRecords(
    List<BridgeTaskRecord> items,
    Future<bool> Function() valid,
  ) async {
    final rows = <BridgeTaskRecordResult>[];
    for (final item in items) {
      final query = BridgeRecordQuery(
        topic: item.topic,
        row: item.row,
        card: item.card,
        page: item.page,
      );
      var visible = 0;
      final result = await owner.records!.readScope(
        RecordScope.fromTask(item, query),
        query,
        owner: active.binding.account.id,
        valid: valid,
        deliver: (card) {
          visible = card.rows.length;
          tools.onCard(card);
        },
        turn: _records,
      );
      rows.add(BridgeTaskRecordResult(state: result, visible: visible));
    }
    return rows;
  }

  Future<T> _ask<T>(
    BridgeTaskNeed need,
    T cancelled,
    AiTaskEvent Function(void Function(T)) build,
  ) {
    if (!current || !identical(_waiting, need)) return Future.value(cancelled);
    final result = Completer<T>();
    emit(
      build((v) {
        if (current && identical(_waiting, need) && !result.isCompleted) {
          result.complete(v);
        }
      }),
    );
    return Future.any([result.future, _stopped.future.then((_) => cancelled)]);
  }

  Future<BridgeTaskLocalStatus> _business(
    BridgeTaskNeed need,
    Future<bool> Function() valid,
  ) async {
    if (!await valid()) return BridgeTaskLocalStatus.cancelled;
    final form = _form = tools.onBusiness!();
    final ui = AiBusinessInteraction(
      choose: (selection) =>
          _ask<int?>(need, null, (reply) => AiTaskOptions(selection, reply)),
      confirm: (op, target) =>
          _ask(need, false, (reply) => AiTaskApproval(op, target, reply)),
      reason: form.reason,
      scan: form.scan,
      files: form.files,
      sport: form.sport,
      venue: form.venue,
      hangzhou: form.hangzhou,
      dismiss: form.dismiss,
    );
    var status = BridgeTaskLocalStatus.skipped;
    void report(AiPhase phase) {
      status = switch (phase) {
        AiPhase.submitting || AiPhase.unknown => BridgeTaskLocalStatus.unknown,
        AiPhase.partial => BridgeTaskLocalStatus.partial,
        AiPhase.applied => BridgeTaskLocalStatus.applied,
        AiPhase.declined => BridgeTaskLocalStatus.declined,
        AiPhase.cancelled => BridgeTaskLocalStatus.cancelled,
        AiPhase.skipped => BridgeTaskLocalStatus.skipped,
        AiPhase.failed => BridgeTaskLocalStatus.failed,
        AiPhase.handoff => BridgeTaskLocalStatus.handoff,
        AiPhase.started ||
        AiPhase.completed ||
        AiPhase.confirmation ||
        AiPhase.interaction ||
        AiPhase.suggestion ||
        AiPhase.authorized ||
        AiPhase.saved ||
        AiPhase.forgotten ||
        AiPhase.recalled => status,
      };
      if (current) tools.onEvent?.call(AiActivity.business, phase);
    }

    try {
      final summary = await owner.business!.runConfirmed(
        need.business!,
        ui,
        prompt: prompt,
        current: valid,
        sources: BusinessSources(
          resources: owner.resources,
          seatPreference:
              need.business!.plan.operation == BridgeAiBusiness.seatReserve &&
                  tools.decide != null &&
                  owner.service.memories is AccountMemories
              ? (owner.service.memories as AccountMemories).seatPreference
              : null,
          previous: _records,
        ),
        onPhase: report,
      );
      if (await valid()) {
        tools.onCard(
          AiToolCard(
            title: '本机办理结果',
            range: '',
            rows: const [],
            coverage: const [],
            note: summary,
            unknown: status == BridgeTaskLocalStatus.unknown,
          ),
        );
      }
      return status;
    } finally {
      _form = null;
    }
  }
}
