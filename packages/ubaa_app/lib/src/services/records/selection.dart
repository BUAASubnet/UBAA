part of '../assistant_records.dart';

extension RecordRequest on AssistantRecords {
  Future<BridgeRecordState> request(
    BridgeTaskRecord query, {
    required String owner,
    required Future<bool> Function() valid,
    required void Function(AiToolCard) deliver,
    RecordTurn? turn,
  }) async {
    var selection = RecordScope.fromTask(query);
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
    if (selection == null) return BridgeRecordState.needsSelection;
    if (selection.kind == BridgeRecordTopic.previous ||
        selection.kind == BridgeRecordTopic.previousDetail) {
      final hit = turn?.resolve(selection, query);
      if (hit == null) return BridgeRecordState.needsSelection;
      if (!await current()) return BridgeRecordState.cancelled;
      if (query.topic == BridgeRecordTopic.previous) {
        if (hit.detail != null) selection.links[0] = hit.detail!;
        selection.actions.addAll(hit.actions);
        turn?.remember(hit.card, selection);
        deliver(hit.card);
        return hit.card.unknown
            ? BridgeRecordState.partial
            : BridgeRecordState.shown;
      }
      selection = hit.detail;
      if (selection == null || selection.kind != query.topic)
        return BridgeRecordState.needsSelection;
    }
    final scope = selection;
    if (scope.kind == BridgeRecordTopic.boyaFit) {
      scope.canRefreshCalendar = turn?.canRefreshCalendar;
    }
    return _read(scope, owner, valid, (card) {
      turn?.remember(card, scope);
      deliver(card);
    });
  }
}
