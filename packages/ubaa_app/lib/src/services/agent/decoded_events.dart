import 'package:ubaa_bindings/ubaa_bindings.dart';

/// 边界处一次性校验后的原生 Dart 3 事件模型，消除消费端的裸 `!`。
sealed class DecodedAgentEvent {
  const DecodedAgentEvent(this.turnId);
  final int turnId;
}

final class AgentDataChangedEvent extends DecodedAgentEvent {
  const AgentDataChangedEvent(super.turnId, this.scopes);
  final List<DataScope> scopes;
}

final class AgentWebSearchDisabledEvent extends DecodedAgentEvent {
  const AgentWebSearchDisabledEvent(super.turnId);
}

final class AgentProgressEvent extends DecodedAgentEvent {
  const AgentProgressEvent(super.turnId);
}

final class AgentReasoningDeltaEvent extends DecodedAgentEvent {
  const AgentReasoningDeltaEvent(super.turnId, this.text);
  final String text;
}

final class AgentTextDeltaEvent extends DecodedAgentEvent {
  const AgentTextDeltaEvent(super.turnId, this.text);
  final String text;
}

final class AgentTextResetEvent extends DecodedAgentEvent {
  const AgentTextResetEvent(super.turnId);
}

final class AgentToolStepEvent extends DecodedAgentEvent {
  const AgentToolStepEvent(super.turnId, this.step);
  final BridgeAgentToolStep step;
}

final class AgentReadCardEvent extends DecodedAgentEvent {
  const AgentReadCardEvent(super.turnId, this.readCard);
  final BridgeAiHistoryCard readCard;
}

final class AgentReceiptCardEvent extends DecodedAgentEvent {
  const AgentReceiptCardEvent(super.turnId, this.item);
  final BridgeAgentReceiptView item;
}

final class AgentFileDeliveryCardEvent extends DecodedAgentEvent {
  const AgentFileDeliveryCardEvent(super.turnId, this.deliveryCard);
  final BridgeFileDeliveryCard deliveryCard;
}

final class AgentNeedEvent extends DecodedAgentEvent {
  const AgentNeedEvent(super.turnId, this.ticket, this.need);
  final BridgeAgentTicket ticket;
  final DecodedAgentNeed need;
}

final class AgentFinishedEvent extends DecodedAgentEvent {
  const AgentFinishedEvent(
    super.turnId, {
    this.usage,
    this.failure,
    this.providerIssue,
    this.httpStatus,
  });
  final BridgeAgentUsage? usage;
  final BridgeAiFailure? failure;
  final ProviderIssue? providerIssue;
  final int? httpStatus;
}

sealed class DecodedAgentNeed {
  const DecodedAgentNeed(this.ticket);
  final BridgeAgentTicket ticket;
}

final class NeedConfirm extends DecodedAgentNeed {
  const NeedConfirm(super.ticket, this.confirmations);
  final List<BridgeAgentConfirmation> confirmations;
}

final class NeedReauth extends DecodedAgentNeed {
  const NeedReauth(super.ticket);
}

final class NeedAppAction extends DecodedAgentNeed {
  const NeedAppAction(super.ticket, this.request);
  final DecodedAppRequest request;
}

final class NeedInteractiveInput extends DecodedAgentNeed {
  const NeedInteractiveInput(super.ticket, this.request);
  final DecodedInteractiveRequest request;
}

sealed class DecodedInteractiveRequest {
  const DecodedInteractiveRequest();
}

final class InteractiveQuestion extends DecodedInteractiveRequest {
  const InteractiveQuestion({
    required this.question,
    required this.options,
    required this.allowCustom,
  });
  final String question;
  final List<String> options;
  final bool allowCustom;
}

final class InteractiveScan extends DecodedInteractiveRequest {
  const InteractiveScan();
}

final class InteractiveExercise extends DecodedInteractiveRequest {
  const InteractiveExercise();
}

final class InteractiveHangzhouCancel extends DecodedInteractiveRequest {
  const InteractiveHangzhouCancel(this.space);
  final Space space;
}

final class InteractiveVenue extends DecodedInteractiveRequest {
  const InteractiveVenue({
    required this.space,
    required this.siteId,
    required this.spaceId,
    required this.timeId,
    required this.timeOrdinal,
    required this.venueSpaceGroupId,
    required this.conflicts,
  });
  final Space space;
  final int siteId;
  final int spaceId;
  final int timeId;
  final int timeOrdinal;
  final int? venueSpaceGroupId;
  final List<String> conflicts;
}

final class InteractiveMalformed extends DecodedInteractiveRequest {
  const InteractiveMalformed();
}

sealed class DecodedAppRequest {
  const DecodedAppRequest();
}

final class AppExecute extends DecodedAppRequest {
  const AppExecute();
}

final class AppOpenPage extends DecodedAppRequest {
  const AppOpenPage(this.page);
  final String page;
}

final class AppUpdateSetting extends DecodedAppRequest {
  const AppUpdateSetting(this.setting, this.value);
  final String setting;
  final String value;
}

final class AppExportIcs extends DecodedAppRequest {
  const AppExportIcs({this.from, this.through, this.includeCompleted});
  final String? from;
  final String? through;
  final bool? includeCompleted;
}

final class AppOpenLiveOrReplay extends DecodedAppRequest {
  const AppOpenLiveOrReplay({
    required this.name,
    this.session,
    required this.replay,
  });
  final String name;
  final String? session;
  final bool replay;
}

final class AppMalformed extends DecodedAppRequest {
  const AppMalformed();
}

const _protocolFailure = BridgeAiError(
  failure: BridgeAiFailure.invalidResponse,
);

DecodedAgentEvent decodeAgentEvent(BridgeAgentEvent raw) => switch (raw.kind) {
  BridgeAgentEventKind.dataChanged => switch (raw.scopes) {
    final scopes? => AgentDataChangedEvent(raw.turnId, scopes),
    null => throw _protocolFailure,
  },
  BridgeAgentEventKind.progress => AgentProgressEvent(raw.turnId),
  BridgeAgentEventKind.reasoningDelta => switch (raw.text) {
    final text? => AgentReasoningDeltaEvent(raw.turnId, text),
    null => throw _protocolFailure,
  },
  BridgeAgentEventKind.textDelta => switch (raw.text) {
    final text? => AgentTextDeltaEvent(raw.turnId, text),
    null => throw _protocolFailure,
  },
  BridgeAgentEventKind.webSearchDisabled => AgentWebSearchDisabledEvent(
    raw.turnId,
  ),
  BridgeAgentEventKind.textReset => AgentTextResetEvent(raw.turnId),
  BridgeAgentEventKind.toolStep => switch (raw.toolStep) {
    final step? => AgentToolStepEvent(raw.turnId, step),
    null => throw _protocolFailure,
  },
  BridgeAgentEventKind.card => switch (raw.card) {
    final card? => _decodeCard(raw.turnId, card),
    null => throw _protocolFailure,
  },
  BridgeAgentEventKind.need => switch (raw.need) {
    final need? => AgentNeedEvent(
      raw.turnId,
      need.ticket,
      decodeAgentNeed(need),
    ),
    null => throw _protocolFailure,
  },
  BridgeAgentEventKind.finished => AgentFinishedEvent(
    raw.turnId,
    usage: raw.usage,
    failure: raw.failure,
    providerIssue: raw.providerIssue,
    httpStatus: raw.httpStatus,
  ),
};

DecodedAgentEvent _decodeCard(int turnId, BridgeAgentCard card) =>
    switch (card.kind) {
      BridgeAgentCardKind.read => switch (card.read) {
        final read? => AgentReadCardEvent(turnId, read),
        null => throw _protocolFailure,
      },
      BridgeAgentCardKind.receipt => switch (card.receipt) {
        final receipt? => AgentReceiptCardEvent(turnId, receipt),
        null => throw _protocolFailure,
      },
      BridgeAgentCardKind.fileDelivery => switch (card.fileDelivery) {
        final delivery? => AgentFileDeliveryCardEvent(turnId, delivery),
        null => throw _protocolFailure,
      },
    };

DecodedAgentNeed decodeAgentNeed(BridgeAgentNeed need) => switch (need.kind) {
  BridgeAgentNeedKind.confirm => NeedConfirm(need.ticket, need.confirmations),
  BridgeAgentNeedKind.reauth => NeedReauth(need.ticket),
  BridgeAgentNeedKind.appAction => switch (need.app) {
    final app? => NeedAppAction(need.ticket, decodeAppRequest(app)),
    null => NeedAppAction(need.ticket, const AppMalformed()),
  },
  BridgeAgentNeedKind.interactiveInput => switch (need.input) {
    final input? => NeedInteractiveInput(
      need.ticket,
      decodeInteractiveRequest(input),
    ),
    null => NeedInteractiveInput(need.ticket, const InteractiveMalformed()),
  },
};

DecodedInteractiveRequest decodeInteractiveRequest(
  BridgeInteractiveRequest input,
) => switch (input.kind) {
  BridgeInteractiveKind.question => switch (input.question) {
    final question? => InteractiveQuestion(
      question: question,
      options: input.options,
      allowCustom: input.allowCustom,
    ),
    null => const InteractiveMalformed(),
  },
  BridgeInteractiveKind.scan => const InteractiveScan(),
  BridgeInteractiveKind.exercise => const InteractiveExercise(),
  BridgeInteractiveKind.hangzhouCancel => switch (input.space) {
    final space? => InteractiveHangzhouCancel(space),
    null => const InteractiveMalformed(),
  },
  BridgeInteractiveKind.venue => _decodeVenue(input),
};

DecodedInteractiveRequest _decodeVenue(BridgeInteractiveRequest input) {
  final row = input.space;
  if (row == null) return const InteractiveMalformed();
  final segment = row.segment;
  final siteRaw = row.site;
  if (segment == null || siteRaw == null) return const InteractiveMalformed();
  final parts = segment.split(':');
  if (parts.length < 2) return const InteractiveMalformed();
  final siteId = int.tryParse(siteRaw);
  final spaceId = int.tryParse(row.id);
  final timeId = int.tryParse(parts.first);
  final timeOrdinal = int.tryParse(parts[1]);
  if (siteId == null ||
      spaceId == null ||
      timeId == null ||
      timeOrdinal == null) {
    return const InteractiveMalformed();
  }
  return InteractiveVenue(
    space: row,
    siteId: siteId,
    spaceId: spaceId,
    timeId: timeId,
    timeOrdinal: timeOrdinal,
    venueSpaceGroupId: int.tryParse(parts.last),
    conflicts: input.conflicts,
  );
}

DecodedAppRequest decodeAppRequest(BridgeAppRequest request) =>
    switch (request.action) {
      BridgeAppAction.execute => const AppExecute(),
      BridgeAppAction.openPage => switch (request.page) {
        final page? => AppOpenPage(page),
        null => const AppMalformed(),
      },
      BridgeAppAction.updateSetting => switch ((
        request.setting,
        request.value,
      )) {
        (final setting?, final value?) => AppUpdateSetting(setting, value),
        _ => const AppMalformed(),
      },
      BridgeAppAction.exportIcs => AppExportIcs(
        from: request.from,
        through: request.through,
        includeCompleted: request.includeCompleted,
      ),
      BridgeAppAction.openLiveOrReplay => switch (request.name) {
        final name? => AppOpenLiveOrReplay(
          name: name,
          session: request.session,
          replay: request.value == 'replay',
        ),
        null => const AppMalformed(),
      },
    };
