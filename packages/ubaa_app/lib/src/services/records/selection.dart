part of '../assistant_records.dart';

extension RecordRequest on AssistantRecords {
  Future<void> bind(
    BridgeAiTurn bridge,
    AiTurnTools tools,
    String prompt,
    String owner,
    Future<bool> Function() valid,
    RecordTurn turn,
  ) async {
    final generation = store.sessionGeneration;
    Future<bool> current() async =>
        turn.current &&
        await valid() &&
        generation == store.sessionGeneration &&
        turn.current &&
        !store.isDisposed &&
        identical(store.activeBridgeClient, client) &&
        (client is! LiveBridgeSessionClient ||
            (client as LiveBridgeSessionClient).accountId == owner);
    await bridge.bindRecord(
      selected: tools.record != null,
      read: (query) => request(
        query,
        selected: tools.record,
        prompt: prompt,
        owner: owner,
        valid: current,
        deliver: tools.onCard,
        turn: turn,
      ),
    );
    await bindLocalGuide(bridge, tools, current);
  }

  Future<BridgeRecordState> request(
    BridgeRecordQuery? query, {
    required AiRecordSelection? selected,
    required String prompt,
    required String owner,
    required Future<bool> Function() valid,
    required void Function(AiToolCard) deliver,
    RecordTurn? turn,
  }) async {
    Future<bool> current() async {
      try {
        return await valid() &&
            !store.isDisposed &&
            identical(store.activeBridgeClient, client) &&
            (client is! LiveBridgeSessionClient ||
                (client as LiveBridgeSessionClient).accountId == owner);
      } on Object {
        return false;
      }
    }

    if (!await current()) return BridgeRecordState.cancelled;
    RecordScope? selection;
    if (selected != null) {
      if (query != null) return BridgeRecordState.cancelled;
      selection = RecordScope.selected(selected);
    } else {
      if (query == null) return BridgeRecordState.cancelled;
      selection = RecordScope.resolve(query, prompt);
      if (selection == null) return BridgeRecordState.needsSelection;
      if (selection.kind == BridgeRecordTopic.previous ||
          selection.kind == BridgeRecordTopic.previousDetail) {
        final hit = turn?.resolve(selection, query);
        if (hit == null) return BridgeRecordState.needsSelection;
        if (!await current()) return BridgeRecordState.cancelled;
        if (query.topic == BridgeRecordTopic.previous) {
          deliver(hit.card);
          if (hit.detail != null) selection.links[0] = hit.detail!;
          selection.actions.addAll(hit.actions);
          turn?.remember(hit.card, selection);
          return hit.card.unknown
              ? BridgeRecordState.partial
              : BridgeRecordState.shown;
        }
        selection = hit.detail;
        if (selection == null) return BridgeRecordState.needsSelection;
      }
    }
    final scope = selection;
    if (scope.kind == BridgeRecordTopic.boyaFit) {
      scope.canRefreshCalendar = turn?.canRefreshCalendar;
    }
    return _read(scope, owner, valid, (card) {
      deliver(card);
      turn?.remember(card, scope);
    });
  }
}
