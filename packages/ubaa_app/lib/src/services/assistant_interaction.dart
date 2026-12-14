part of 'assistant_chat.dart';

const _categories = {
  'courses': AiDataCategory.calendar,
  'exams': AiDataCategory.calendar,
  'schedule': AiDataCategory.calendar,
  'agenda': AiDataCategory.agenda,
  'assignments': AiDataCategory.assignments,
  'assignment_body': AiDataCategory.assignmentBody,
  'library_loans': AiDataCategory.loans,
  'bookings': AiDataCategory.venues,
  'venues': AiDataCategory.venues,
  'library_seats': AiDataCategory.venues,
  'booking': AiDataCategory.bookingDetail,
  'free_classrooms': AiDataCategory.classrooms,
  'grades': AiDataCategory.grades,
  'credits': AiDataCategory.grades,
  'evaluations': AiDataCategory.calendar,
  'boya_available': AiDataCategory.boya,
  'boya_enrolled': AiDataCategory.boya,
  'boya_progress': AiDataCategory.boya,
  'profile': AiDataCategory.profile,
  'campus_card': AiDataCategory.cardBalance,
  'network': AiDataCategory.network,
  'unread_mail_count': AiDataCategory.unreadMail,
  'exercise_progress': AiDataCategory.exercise,
  'campus_guide': AiDataCategory.notices,
  'app_status': AiDataCategory.profile,
  'finance': AiDataCategory.finance,
  'fitness': AiDataCategory.health,
  'memory_body': AiDataCategory.memoryBody,
  'bhpan': AiDataCategory.files,
  'cloud_print': AiDataCategory.files,
  'course_materials': AiDataCategory.files,
  'spoc_files': AiDataCategory.files,
  'file_body': AiDataCategory.fileBody,
};
BridgeAgentCategory _category(String name) => BridgeAgentCategory(
  name: name,
  kind: switch (name) {
    'booking' || 'assignment_body' => BridgeAgentCategoryKind.detail,
    'finance' ||
    'fitness' ||
    'memory_body' ||
    'file_body' => BridgeAgentCategoryKind.sensitive,
    _ => BridgeAgentCategoryKind.daily,
  },
);

extension _Interaction on _AssistantChat {
  Future<BridgeAgentReply> interact(
    BridgeAgentNeed need,
    AgentHostResourceStore resources,
  ) async {
    if (!current) throw const AiException('步骤已失效');
    switch (need.kind) {
      case BridgeAgentNeedKind.permission:
        final category = _categories[need.category!.name];
        var decision = BridgeAgentDecision.deny;
        if (category != null &&
            (category != AiDataCategory.memoryBody || id != null)) {
          decision = profile.allows(category)
              ? BridgeAgentDecision.allowAlways
              : await permissionDecisions.putIfAbsent(
                  category,
                  () => _askPermission(category),
                );
        }
        return BridgeAgentReply(
          kind: BridgeAgentReplyKind.permission,
          decision: decision,
        );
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

  Future<BridgeAgentDecision> _askPermission(AiDataCategory category) async {
    final choice = Completer<AiTaskPermissionChoice>();
    tools.onTask(
      AiTaskPermission(category, (value) {
        if (current && !choice.isCompleted) choice.complete(value);
      }),
    );
    switch (await choice.future) {
      case AiTaskPermissionChoice.once:
        if (!once) await history?.markOnce();
        once = true;
        return BridgeAgentDecision.allowOnce;
      case AiTaskPermissionChoice.always:
        await allow(category);
        return BridgeAgentDecision.allowAlways;
      case AiTaskPermissionChoice.deny:
        return BridgeAgentDecision.deny;
    }
  }

  Future<void> allow(AiDataCategory category) async {
    await binding.accounts.materials.coordinate(() async {
      if (!current || !await valid() || !current)
        throw const AiException('模型服务已变更');
      final next = profile.copyWith(
        permissions: AiProfilePermissions(
          categories: {...?profile.permissions?.categories, category},
        ),
      );
      await owner._store.save(storedProfile(next, null));
      profile = next;
      owner._agentProfile = next;
    });
    if (current) tools.onTask(AiTaskPermissionSaved(category));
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
    (authorize) => checkReceipt(item, authorize),
  );
  Future<AiLedgerReceipt?> checkReceipt(
    BridgeAgentReceiptView item,
    Future<bool> Function(AiDataCategory) authorize,
  ) async {
    if (!sameSession || owner._chat != null || owner._checking) return null;
    owner._checking = true;
    AiLedgerReceipt? result;
    try {
      final check = AgentTurnRunner(
        session,
        valid: valid,
        host: host,
        interact: (need, resources) async {
          if (need.kind != BridgeAgentNeedKind.permission)
            throw const AiException('只读核对不能发起办理');
          final category = _categories[need.category?.name];
          final allowed = category != null && await authorize(category);
          return BridgeAgentReply(
            kind: BridgeAgentReplyKind.permission,
            decision: allowed
                ? BridgeAgentDecision.allowOnce
                : BridgeAgentDecision.deny,
          );
        },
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
