part of 'session.dart';

/// 只恢复原卡的只读条件或核实事项版本，不从历史重新构造聊天和操作。
extension TaskHistory on AssistantTasks {
  Future<AiTaskCard> refresh(
    BridgeAiHistory db,
    AiHistoryCardKey key,
    AiModelProfile profile,
  ) => _readCard(db, key, profile, (active, page, identity, check) async {
    final query = await active.turn.historyCardQuery(
      conversation: page,
      access: await check(const []),
      key: identity,
    );
    final categories = switch (query.kind) {
      BridgeTaskReadKind.loans => const [AiDataCategory.loans],
      BridgeTaskReadKind.venues => const [AiDataCategory.venues],
      BridgeTaskReadKind.schedule ||
      BridgeTaskReadKind.exams => const [AiDataCategory.calendar],
      BridgeTaskReadKind.busy || BridgeTaskReadKind.free => const [
        AiDataCategory.calendar,
        AiDataCategory.agenda,
        AiDataCategory.venues,
      ],
    };
    final BridgeTaskCard card;
    if (query.kind == BridgeTaskReadKind.loans ||
        query.kind == BridgeTaskReadKind.venues) {
      final reader = TaskBusiness(
        business: business,
        resources: resources,
        tools: null,
      );
      try {
        card = await reader.refreshHistory(
          query,
          current: () async {
            await check(categories);
            return true;
          },
        );
      } finally {
        reader.dismiss();
      }
    } else {
      await _bindCalendar(active);
      card = await active.turn.refreshHistoryCalendar(
        conversation: page,
        access: await check(categories),
        key: identity,
      );
    }
    if (card.kind != query.kind) throw const AiException('查询内容已变化，请重新打开对话。');
    return projectTaskCard(card, history: true);
  });

  Future<AgendaItem> recheck(
    BridgeAiHistory db,
    AiHistoryCardKey key,
    AiModelProfile profile,
  ) => _readCard(db, key, profile, (active, page, identity, check) async {
    final access = await check(const [AiDataCategory.agenda]);
    final item = await active.turn.recheckHistoryItem(
      conversation: page,
      access: access,
      key: identity,
      agenda: _taskAgenda(access.account),
    );
    return fromAgendaItem(item);
  });

  Future<T> _readCard<T>(
    BridgeAiHistory db,
    AiHistoryCardKey key,
    AiModelProfile profile,
    Future<T> Function(
      ActiveAssistantTurn,
      BridgeAiConversation,
      BridgeAiHistoryCardKey,
      Future<BridgeTaskAccess> Function(List<AiDataCategory>),
    )
    read,
  ) async {
    final initial = revision;
    final generation = resources?.sessionGeneration;
    final active = await connection.begin(expectedProfile: profile);
    final turn = active.turn;
    _historyReads.add(turn);
    BridgeAiConversation? page;
    try {
      page = db.conversation(service: active.service, id: key.conversationId);
      final identity = BridgeAiHistoryCardKey(
        revision: key.revision,
        turn: key.turn,
        card: key.card,
      );
      Future<BridgeTaskAccess> check(List<AiDataCategory> categories) async {
        final access = await _taskAccess(
          active,
          profile,
          categories: categories,
        );
        if (initial != revision || !hasSession(generation)) {
          throw const AiException('模型或账号已变更。');
        }
        return access;
      }

      final result = await read(active, page, identity, check);
      // 原生层在定位卡片时核对版本。网络读取期间对话也可能已删除或续聊。
      final latest = await db.messages(id: key.conversationId);
      if (latest.revision.toInt() != key.revision) {
        throw const AiException('对话已变化，请重新打开。');
      }
      await check(const []);
      return result;
    } on BridgeAiError catch (error) {
      if (error.failure == BridgeAiFailure.history) {
        throw const AiException('原事项或对话已变化，请重新选择。');
      }
      throw assistantFailure(error);
    } finally {
      _historyReads.remove(turn);
      turn.dispose();
      page?.dispose();
    }
  }
}
