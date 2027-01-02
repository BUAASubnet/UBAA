part of 'assistant_chat.dart';

extension _Interaction on _AssistantChat {
  Future<BridgeAgentReply> interact(DecodedAgentNeed need) async {
    if (!current) throw const AiException('步骤已失效');
    switch (need) {
      case NeedConfirm(:final confirmations):
        final decision = Completer<AiApprovalDecision>();
        if (confirmations.isEmpty || tools.readOnly) {
          return const BridgeAgentReply(
            kind: BridgeAgentReplyKind.confirm,
            approved: false,
          );
        }
        final items = [
          for (final item in confirmations)
            AiApprovalItem(
              target: item.target,
              consequence: item.consequence,
              conflicts: item.conflicts,
              tool: item.tool,
              isLocal: item.isLocal,
              agenda: item.agenda == null
                  ? null
                  : AiAgendaProposal(
                      action: item.agenda!.action,
                      isTask: item.agenda!.isTask,
                      title: item.agenda!.title,
                      start: item.agenda!.start,
                      end: item.agenda!.end,
                      allDay: item.agenda!.allDay,
                      courseName: item.agenda!.courseName,
                      note: item.agenda!.note,
                    ),
              fileWrite: item.fileWrite == null
                  ? null
                  : AiFileWriteProposal(
                      kind: switch (item.fileWrite!.kind) {
                        FileWriteKind.uploadBhpan =>
                          AiFileWriteKind.uploadBhpan,
                        FileWriteKind.submitSpoc => AiFileWriteKind.submitSpoc,
                        FileWriteKind.cloudPrint => AiFileWriteKind.cloudPrint,
                      },
                      needsLocalFile: item.fileWrite!.needsLocalFile,
                      destinationLabel: item.fileWrite!.destinationLabel,
                      sourceName: item.fileWrite!.sourceName,
                      sourceSize: item.fileWrite!.sourceSize,
                      sourceOrigin: item.fileWrite!.sourceOrigin,
                      resolvedName: item.fileWrite!.resolvedName,
                      deadline: item.fileWrite!.deadline,
                      allowedExtensions: item.fileWrite!.allowedExtensions,
                      existingSubmission: item.fileWrite!.existingSubmission,
                      courseName: item.fileWrite!.courseName,
                      assignmentTitle: item.fileWrite!.assignmentTitle,
                    ),
              mail: item.mail == null
                  ? null
                  : AiMailDraftProposal(
                      sender: item.mail!.sender,
                      bindingEpoch: item.mail!.bindingEpoch,
                      send: item.mail!.send,
                      request: item.mail!.request,
                    ),
            ),
        ];
        final (operation, accept, reject) = _approvalLabels(items);
        tools.onTask(
          AiTaskApproval.structured(
            operation: operation,
            items: items,
            accept: accept,
            reject: reject,
            respondDecision: (value) {
              if (current && !decision.isCompleted) decision.complete(value);
            },
          ),
        );
        final resolved = await decision.future;
        return BridgeAgentReply(
          kind: BridgeAgentReplyKind.confirm,
          approved: resolved.approved,
          selectedIndices: resolved.selectedIndices == null
              ? null
              : Uint32List.fromList(resolved.selectedIndices!),
          edits: resolved.edits.isEmpty
              ? null
              : [
                  for (final edit in resolved.edits)
                    BridgeAgentConfirmationEdit(
                      index: edit.index,
                      title: edit.title,
                      start: edit.start,
                      end: edit.end,
                      allDay: edit.allDay,
                      clearCourse: edit.clearCourse,
                      note: edit.note,
                      localFilePath: edit.localFilePath,
                      localFileName: edit.localFileName,
                    ),
                ],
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
        next._store.accountId != binding.accountId ||
        !identical(next.service.resources, owner.service.resources)) {
      login!.complete(false);
      return;
    }
    if (!identical(owner, next)) {
      owner._chat = null;
      owner._agent = null;
      if (identical(owner._settling, _settled.future)) owner._settling = null;
      next.reset();
      next._agent = session;
      next._agentUsesKey = usesKey;
      next._agentProfile = profile;
      next._chat = this;
      next._settling = _settled.future;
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
    final nextHistory = await db.beginAgent(
      account: binding.accountId,
      service: profile.id,
      id: id,
    );
    if (!current) {
      nextHistory.dispose();
      return false;
    }
    final previous = history;
    history = nextHistory;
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
              accountId: binding.accountId,
              authGeneration: binding.authGeneration,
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
    actionLabel: item.actionLabel,
    agendaId: item.agendaId,
    mailStatus: item.mailStatus,
  );
}

(String, String, String) _approvalLabels(List<AiApprovalItem> items) {
  final count = items.length;
  final allAgenda = items.every((item) => item.agenda != null);
  if (allAgenda) {
    final allCreate = items.every((item) => item.agenda!.action == 'create');
    if (allCreate) {
      final allTask = items.every((item) => item.agenda!.isTask);
      final allEvent = items.every((item) => !item.agenda!.isTask);
      if (allTask) {
        return (count == 1 ? '新建待办' : '新建 $count 项待办', '添加待办', '取消');
      }
      if (allEvent) {
        return (count == 1 ? '新建日程' : '新建 $count 项日程', '加入日程', '取消');
      }
      return ('新建 $count 项日程与待办', '全部添加', '取消');
    }
    if (count == 1) {
      final label = items.single.consequence.trim();
      return (label.isEmpty ? '更新日程' : label, '确认', '取消');
    }
    return ('更新 $count 项日程', '确认更新', '取消');
  }
  if (count == 1) {
    final mail = items.single.mail;
    if (mail != null) {
      return mail.send ? ('发送校园邮件', '确认发送', '取消') : ('保存邮件草稿', '确认存草稿', '取消');
    }
    final fileWrite = items.single.fileWrite;
    if (fileWrite != null) {
      return switch (fileWrite.kind) {
        AiFileWriteKind.uploadBhpan => ('上传文件到北航云盘', '确认上传', '取消'),
        AiFileWriteKind.submitSpoc => ('提交 SPOC 作业', '确认提交', '取消'),
        AiFileWriteKind.cloudPrint => ('提交图书馆云打印', '确认打印', '取消'),
      };
    }
    final label = items.single.consequence.trim();
    return (label.isEmpty ? '办理' : label, '确认办理', '不办理');
  }
  return ('办理 $count 项', '确认办理', '不办理');
}
