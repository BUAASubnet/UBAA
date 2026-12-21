part of 'assistant_chat.dart';

extension _Interaction on _AssistantChat {
  Future<BridgeAgentReply> interact(DecodedAgentNeed need) async {
    if (!current) throw const AiException('步骤已失效');
    switch (need) {
      case NeedConfirm(:final confirmations):
        final accepted = Completer<bool>();
        if (confirmations.isEmpty || tools.readOnly) {
          return const BridgeAgentReply(
            kind: BridgeAgentReplyKind.confirm,
            approved: false,
          );
        }
        final rows = [
          for (final (index, item) in confirmations.indexed)
            [
              '${index + 1}. ${item.target}',
              for (final conflict in item.conflicts) '冲突：$conflict',
              '后果：${item.consequence}',
            ].join('\n'),
        ];
        tools.onTask(
          AiTaskApproval('办理 ${confirmations.length} 项', rows.join('\n\n'), (
            value,
          ) {
            if (current && !accepted.isCompleted) accepted.complete(value);
          }),
        );
        return BridgeAgentReply(
          kind: BridgeAgentReplyKind.confirm,
          approved: await accepted.future,
        );
      case NeedInteractiveInput(:final request):
        switch (request) {
          case InteractiveMalformed():
            return UiHost.cancelled;
          case InteractiveQuestion(
            :final question,
            :final options,
            :final allowCustom,
          ):
            final answer = Completer<String?>();
            tools.onTask(
              AiTaskQuestion(
                question: question,
                options: options,
                allowCustom: allowCustom,
                respond: (value) {
                  if (current && !answer.isCompleted) answer.complete(value);
                },
              ),
            );
            return BridgeAgentReply(
              kind: UiHost.kind,
              answer: await answer.future,
            );
          case InteractiveScan() ||
              InteractiveExercise() ||
              InteractiveHangzhouCancel() ||
              InteractiveVenue():
            if (tools.readOnly) return UiHost.cancelled;
            final business = owner.service.business;
            final ui = interaction ??= tools.onBusiness?.call();
            final store = owner.service.resources;
            if (business == null || store == null || ui == null) {
              return UiHost.cancelled;
            }
            return UiHost(business, store, ui, valid).collect(request);
        }
      case NeedAppAction(:final request):
        return appActions.runAppAction(
          request,
          valid,
          tools.hostActions,
          tools.readOnly,
        );
      case NeedReauth():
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
    final db = await owner._database();
    if (!current) return false;
    final previous = history;
    history = await db.beginAgent(
      account: binding.account.id,
      service: profile.id,
      id: id,
    );
    previous?.dispose();
    final accepted =
        current &&
        await withHandles(
          (handles) => session.handoffReauth(
            client: handles.client!,
            agenda: handles.agenda,
            memories: handles.memories,
            ticket: ticket,
            access: BridgeAgentAccess(
              offline: offline,
              accountId: binding.account.id,
              authGeneration: binding.generation,
            ),
          ),
        );
    if (accepted && current) owner._agentKey = sessionIdentity;
    return accepted;
  }

  AiLedgerReceipt receipt(BridgeAgentReceiptView item) => AiLedgerReceipt(
    item.operation,
    item.tool,
    item.target,
    AiLedgerState.values.byName(item.state.name),
    item.reason,
  );
}
