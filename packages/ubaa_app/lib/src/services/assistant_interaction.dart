part of 'assistant_chat.dart';

extension _Interaction on _AssistantChat {
  Future<BridgeAgentReply> interact(
    BridgeAgentNeed need,
    AgentHostResourceStore resources,
  ) async {
    if (!current) throw const AiException('步骤已失效');
    switch (need.kind) {
      case BridgeAgentNeedKind.confirm:
        final accepted = Completer<bool>();
        final list = need.confirmations;
        if (list.isEmpty || tools.readOnly)
          return const BridgeAgentReply(
            kind: BridgeAgentReplyKind.confirm,
            approved: false,
          );
        final rows = [
          for (final (index, item) in list.indexed)
            [
              '${index + 1}. ${item.target}',
              for (final conflict in item.conflicts) '冲突：$conflict',
              '后果：${item.consequence}',
            ].join('\n'),
        ];
        tools.onTask(
          AiTaskApproval('办理 ${list.length} 项', rows.join('\n\n'), (value) {
            if (current && !accepted.isCompleted) accepted.complete(value);
          }),
        );
        return BridgeAgentReply(
          kind: BridgeAgentReplyKind.confirm,
          approved: await accepted.future,
        );
      case BridgeAgentNeedKind.hostInput:
        return const BridgeAgentReply(kind: BridgeAgentReplyKind.hostInput);
      case BridgeAgentNeedKind.hostCall || BridgeAgentNeedKind.reauth:
        throw StateError('交互类型错误');
    }
  }

  bool waitingFor(AiTaskAuthentication request) =>
      current &&
      identical(authentication, request) &&
      login?.isCompleted == false;
  void authenticated(AiTaskAuthentication request, AssistantChat next) {
    if (!waitingFor(request)) return;
    if (next.service.resources?.sessionGeneration != generation ||
        next._store.accountId != binding.account.id ||
        !identical(next.service.resources, owner.service.resources)) {
      login!.complete(false);
      return;
    }
    if (!identical(owner, next)) {
      owner._chat = null;
      owner._agent = null;
      owner._host = null;
      next.reset();
      next._agent = session;
      next._agentUsesKey = usesKey;
      next._agentProfile = profile;
      next._chat = this;
      owner = next;
    }
    login!.complete(true);
  }

  Future<bool> reauth(BridgeAgentTicket ticket) async {
    final wait = login = Completer<bool>();
    final request = authentication = AiTaskAuthentication(
      cancel: () {
        if (!wait.isCompleted) wait.complete(false);
      },
      continuesWith: (service) => identical(owner.service, service),
    );
    tools.onTask(request);
    if (!await wait.future || !current) return false;
    final bound = await owner._store.loadBound();
    binding = bound.binding;
    generation = owner.service.resources?.sessionGeneration;
    if (!await valid() || !current) return false;
    final scope = await owner.service.capture(binding);
    try {
      if (!current) return false;
      owner._host = null;
      if (id != null) {
        history?.dispose();
        history = await (await owner._database()).beginAgent(
          scope: scope,
          account: binding.account.id,
          service: profile.id,
          id: id!,
        );
      }
      final accepted =
          current &&
          await session.handoffReauth(
            ticket: ticket,
            scope: scope,
            accountId: binding.account.id,
            authGeneration: BigInt.from(binding.generation),
          );
      if (accepted && current) owner._agentKey = sessionIdentity;
      return accepted;
    } finally {
      scope.dispose();
    }
  }

  AiLedgerReceipt receipt(BridgeAgentReceiptView item) => AiLedgerReceipt(
    item.operation,
    item.tool,
    item.target,
    AiLedgerState.values.byName(item.state.name),
    item.reason,
    () => checkReceipt(item),
  );
  Future<AiLedgerReceipt?> checkReceipt(BridgeAgentReceiptView item) async {
    if (!sameSession || owner._chat != null || owner._checking) return null;
    owner._checking = true;
    AiLedgerReceipt? result;
    try {
      final check = AgentTurnRunner(
        session,
        valid: valid,
        host: host,
        interact: (_, _) async => throw const AiException('只读核对不能发起办理'),
        onEvent: (event) {
          if (event.card?.receipt case final view?) result = receipt(view);
        },
      );
      await check.run(
        () =>
            session.checkOperation(tool: item.tool, operation: item.operation),
      );
      return result;
    } finally {
      owner._checking = false;
    }
  }
}
