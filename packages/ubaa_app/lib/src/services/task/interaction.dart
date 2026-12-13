part of 'session.dart';

extension _TaskInteraction on AssistantTask {
  Future<BridgeTaskReply?> _respond(BridgeTaskNeed need) async {
    _check(need);
    final answer = _answer = Completer<BridgeTaskReply?>();
    void reply(BridgeTaskReply? value) {
      if (!answer.isCompleted && current && identical(_waiting, need)) {
        answer.complete(value);
      }
    }

    void accept(BridgeTaskReplyKind kind, bool value) =>
        reply(BridgeTaskReply(kind: kind, accepted: value, reads: const []));
    switch (need.kind) {
      case BridgeTaskNeedKind.permission:
        final category = _category(need.category!);
        if (!need.sharingSummary && profile.allows(category)) {
          reply(
            const BridgeTaskReply(
              kind: BridgeTaskReplyKind.permissionSaved,
              reads: [],
            ),
          );
          break;
        }
        emit(
          AiTaskPermission(category, (choice) {
            switch (choice) {
              case AiTaskPermissionChoice.once:
                accept(BridgeTaskReplyKind.permission, true);
              case AiTaskPermissionChoice.deny:
                accept(BridgeTaskReplyKind.permission, false);
              case AiTaskPermissionChoice.always:
                if (!need.sharingSummary) reply(null);
            }
          }, summaryOnly: need.sharingSummary),
        );
      case BridgeTaskNeedKind.selection:
        final choices = List<String>.unmodifiable(need.choices);
        emit(
          AiTaskSelection(choices, (reference) {
            if (reference == null) {
              reply(
                const BridgeTaskReply(
                  kind: BridgeTaskReplyKind.cancel,
                  reads: [],
                ),
              );
            } else if (choices.contains(reference)) {
              reply(
                BridgeTaskReply(
                  kind: BridgeTaskReplyKind.selection,
                  reference: reference,
                  reads: const [],
                ),
              );
            }
          }),
        );
      case BridgeTaskNeedKind.confirmation:
        final action = need.action!;
        emit(
          AiTaskConfirmation(
            AiTaskAction.values.byName(action.kind.name),
            action.reference,
            action.content == null ? null : fromAgendaContent(action.content!),
            (accepted) => accept(BridgeTaskReplyKind.confirmation, accepted),
          ),
        );
      case BridgeTaskNeedKind.authentication:
        final source = owner.service;
        final auth = _authentication = AiTaskAuthentication(
          cancel: () => accept(BridgeTaskReplyKind.authenticated, false),
          continuesWith: (service) =>
              !identical(source, service) &&
              identical(owner.service, service) &&
              !_stopped.isCompleted,
        );
        emit(auth);
      case BridgeTaskNeedKind.study || BridgeTaskNeedKind.schedule:
        _answer = null;
        return Future.any([_plan(need), _stopped.future.then((_) => null)]);
      case BridgeTaskNeedKind.memory ||
          BridgeTaskNeedKind.guide ||
          BridgeTaskNeedKind.business ||
          BridgeTaskNeedKind.records:
        _answer = null;
        return Future.any([_local(need), _stopped.future.then((_) => null)]);
      case BridgeTaskNeedKind.reads ||
          BridgeTaskNeedKind.review ||
          BridgeTaskNeedKind.submit ||
          BridgeTaskNeedKind.check:
        _answer = null;
        return Future.any([_host(need), _stopped.future.then((_) => null)]);
    }
    try {
      return await answer.future;
    } finally {
      _authentication = null;
      _answer = null;
    }
  }

  Future<BridgeTaskReply> _plan(BridgeTaskNeed need) => TaskPlanning(
    active,
    tools,
    owner.campus,
    owner.resources!,
    () => current,
  ).runPlanner(need, () => _access(need), (build) => _ask(need, false, build));

  Future<BridgeTaskReply> _host(BridgeTaskNeed need) async {
    Future<bool> valid() async {
      try {
        await _access(need);
        return current && identical(_waiting, need);
      } on AiException {
        return false;
      }
    }

    Future<void> readCalendar() async {
      final access = await _access(need);
      await active.turn.readTaskCalendar(ticket: need.ticket, access: access);
    }

    final executor = business ??= TaskBusiness(
      business: owner.business,
      resources: owner.resources,
      tools: tools,
    );
    try {
      return await executor.respond(
        need,
        current: valid,
        readCalendar: readCalendar,
      );
    } on Object {
      // 交接后失联由 Rust 根据步骤判定是否可能已发送。
      return const BridgeTaskReply(
        kind: BridgeTaskReplyKind.interrupted,
        reads: [],
      );
    }
  }
}
