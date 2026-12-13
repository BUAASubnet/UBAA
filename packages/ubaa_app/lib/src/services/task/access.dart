part of 'session.dart';

AiDataCategory _category(BridgeTaskCategory value) =>
    AiDataCategory.values.byName(value.name);

extension _TaskAccess on AssistantTask {
  bool get _allowMemory =>
      conversationId != null &&
      !tools.readOnly &&
      tools.notice == null &&
      tools.agenda?.selection == null;

  void _check(BridgeTaskNeed? need) {
    if (!current ||
        !owner.hasSession(sessionGeneration) ||
        need != null && !identical(_waiting, need)) {
      throw const AiException('任务已取消或步骤已失效。');
    }
  }

  Future<BridgeTaskAccess> _access([BridgeTaskNeed? need]) async {
    _check(need);
    final result = await owner._taskAccess(
      active,
      profile,
      initialProfile: initialProfile,
      categories: need?.requiredCategories.map(_category) ?? const [],
      requireAutomatic: need?.automatic == true,
      tools: tools,
      memory: _allowMemory,
    );
    _check(need);
    return result;
  }

  Future<void> _allowAlways(BridgeTaskNeed need) async {
    if (need.kind != BridgeTaskNeedKind.permission || need.sharingSummary) {
      throw const AiException('授权步骤已失效。');
    }
    final category = _category(need.category!);
    final connection = owner.connection;
    // 在同一材料锁内核实原配置并只追加本人刚选中的类别。普通保存仍取消旧轮。
    profile = await connection.access(
      () => active.binding.accounts.materials.coordinate(() async {
        await _access(need);
        final updated = profile.copyWith(
          permissions: AiProfilePermissions(
            categories: {...?profile.permissions?.categories, category},
            automatic: profile.automatic,
          ),
        );
        await connection.store.save(storedProfile(updated, null));
        return updated;
      }),
    );
    await _access(need);
    emit(AiTaskPermissionSaved(category));
  }
}

extension _TaskProfileAccess on AssistantTasks {
  Future<void> _bindCalendar(
    ActiveAssistantTurn active, {
    AiCampus? selected,
  }) async {
    final source = campus;
    if (source == null) return;
    final id = active.binding.account.id;
    final backend = source.client.agendaBackend;
    // 未打开日历时由 Rust 标记该来源失败，混合查询的其他来源仍可交付。
    if (backend is! LiveAgendaBackend || backend.openStore == null) return;
    await active.turn.bindTaskCalendar(
      client: source.client.assistantSyncClient(id),
      agenda: _taskAgenda(id),
      input: AssistantCampus.inputFor(source.store, selected),
    );
  }

  BridgeAgendaStore _taskAgenda(String id) {
    final backend = campus?.client.agendaBackend;
    if (backend is! LiveAgendaBackend ||
        backend.openAccountId != id ||
        backend.openStore == null) {
      throw const AiException('当前账号的日历尚未就绪。');
    }
    return backend.openStore!;
  }

  Future<BridgeTaskAccess> _taskAccess(
    ActiveAssistantTurn active,
    AiModelProfile profile, {
    required Iterable<AiDataCategory> categories,
    AiTurnTools? tools,
    AiModelProfile? initialProfile,
    bool requireAutomatic = false,
    bool memory = false,
  }) async {
    final initial = revision;
    final binding = active.binding;
    final client = business?.client;
    if (client is LiveBridgeSessionClient &&
        client.accountId != binding.account.id) {
      throw const AiException('业务账号已变更，请重新登录。');
    }
    await connection.access(binding.validate);
    if (!await connection.access(connection.store.assistantEnabled)) {
      throw const AiException('助手已停用。');
    }
    final saved = (await connection.access(connection.store.load)).firstOrNull;
    if (saved == null ||
        !active.usesKey(saved.apiKey) ||
        saved.name != profile.name ||
        saved.fullAccess != profile.fullAccess ||
        saved.campusAccess != profile.campusAccess ||
        saved.probe != profile.probe) {
      throw const AiException('模型配置已变更，请重新确认接收方。');
    }
    final latest = profile.requireAccess(
      displayProfile(saved),
      categories: categories,
      automatic: requireAutomatic,
    );
    if (initial != revision) throw const AiException('账号或服务已变更。');
    final school =
        tools != null &&
        !tools.readOnly &&
        business != null &&
        tools.onBusiness != null;
    final agenda =
        tools != null &&
        resources?.agendaService != null &&
        tools.agenda != null;
    final automatic = school && latest.automaticRenewal;
    if (school && latest.automaticRenewal != profile.automaticRenewal ||
        (requireAutomatic && !automatic)) {
      throw const AiException('自动办理权限已变更，请重新确认。');
    }
    return BridgeTaskAccess(
      guide: tools?.guide != null,
      memory: memory,
      account: binding.account.id,
      generation: BigInt.from(binding.generation),
      service: latest.id,
      binding: BigInt.from(revision),
      enabled: true,
      automatic: automatic,
      school: school,
      records: records != null,
      files: school && tools.filesAvailable,
      agenda: agenda,
      // Rust 持有启动时的类别快照。新增类别本轮通过原票回复，下一轮才进入快照。
      categories: [
        for (final category in aiTaskCategories)
          if ((initialProfile ?? latest).allows(category))
            BridgeTaskCategory.values.byName(category.name),
      ],
    );
  }
}
