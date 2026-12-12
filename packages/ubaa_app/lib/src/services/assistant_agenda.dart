part of 'assistant.dart';

extension on AccountAssistant {
  void _dropSavedPage() {
    _savedPage?.dispose();
    _savedPage = null;
    _savedKey = null;
  }

  BridgeAiConversation _conversation(
    BridgeAiHistory db,
    Object? session,
    String id,
    String service,
  ) {
    if (session == null) {
      _dropSavedPage();
      return db.conversation(service: service, id: id);
    }
    final key = (session: session, id: id, service: service);
    if (_savedKey != key) _dropSavedPage();
    _savedKey = key;
    return _savedPage ??= db.conversation(service: service, id: id);
  }

  Future<String?> _handleAgenda(
    BridgeAiTurn turn,
    BridgeAiConversation page,
    String prompt,
    AiModelProfile expected,
    AiAgendaTurn agenda,
    bool Function() current,
  ) async {
    final store = resources;
    final service = store?.agendaService;
    final generation = service?.accountGeneration;
    bool sameOwner() =>
        service != null &&
        identical(store?.agendaService, service) &&
        service.accountId == _store.accountId &&
        service.accountGeneration == generation;
    Future<bool> valid() async {
      if (!current()) return false;
      try {
        if (sameOwner()) {
          final profile = (await profiles()).firstOrNull;
          if (current() &&
              sameOwner() &&
              profile?.id == expected.id &&
              profile?.baseUrl == expected.baseUrl &&
              profile?.model == expected.model &&
              profile?.name == expected.name &&
              profile?.fullAccess == expected.fullAccess) {
            return true;
          }
        }
      } on AiException {
        // 账号不可核实时撤销本轮，不能把失效伪装成用户拒绝。
      }
      if (current()) turn.cancel();
      return false;
    }

    final host = AssistantAgendaHost(service, agenda, valid, () {
      if (sameOwner()) store?.notifyAgendaChanged();
    });
    final selection = agenda.selection;
    if (selection != null &&
        (selection.numbers.isEmpty ||
            selection.numbers.any((n) => n < 1 || n > 31))) {
      throw const AiException('请重新选择复习时段。');
    }
    final receipt = await turn.handleAgenda(
      conversation: page,
      input: BridgeAiAgendaInput(
        alias: _store.accountId,
        service: expected.id,
        number: BigInt.from(agenda.number),
        prompt: prompt,
        fullAccess: expected.fullAccess,
        selection: selection == null
            ? null
            : BridgeAiStudySelection(
                cardId: selection.cardId,
                numbers: Uint8List.fromList(selection.numbers),
              ),
      ),
      host: host.call,
    );
    if (receipt == null || !current()) return null;
    await _access(_store.validateOwner);
    if (!current()) return null;
    agenda.onReceipt(switch (receipt.status) {
      BridgeAiAgendaStatus.applied => AiAgendaStatus.applied,
      BridgeAiAgendaStatus.declined => AiAgendaStatus.declined,
      BridgeAiAgendaStatus.failed => AiAgendaStatus.failed,
      BridgeAiAgendaStatus.unknown => AiAgendaStatus.unknown,
    }, receipt.historyUnsaved);
    return receipt.message;
  }
}
