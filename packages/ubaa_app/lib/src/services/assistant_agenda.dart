import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_store.dart';
import 'assistant_agenda_host.dart';
import 'assistant_campus.dart';

/// 一轮对话共享账号和接收方，只有本机回执能改变执行状态。
final class AssistantActions {
  AssistantActions({
    required this.accountId,
    required this.resources,
    required this.campus,
    required this.profiles,
    required this.validateOwner,
    required this.current,
    required this.onEvent,
    required this.onCard,
  });
  final Future<void> Function(BridgeAiEvent) onEvent;
  final void Function(BridgeAiCard) onCard;
  bool? _campusGranted;
  Future<bool> _authorizeCalendar(AiTurnTools tools) async {
    if (_campusGranted case final granted?) return granted;
    final consent = await _ask(tools, false);
    return _campusGranted = consent != null && current();
  }

  final String accountId;
  final ResourceStore? resources;
  final AssistantCampus? campus;
  final Future<List<AiModelProfile>> Function() profiles;
  final Future<void> Function() validateOwner;
  final bool Function() current;

  Future<String?> prepare(
    BridgeAiTurn turn,
    BridgeAiConversation page,
    String prompt,
    AiModelProfile expected,
    AiTurnTools tools, {
    required bool campusAccess,
  }) async {
    final agenda = tools.agenda!;
    final canAsk =
        campus != null &&
        tools.requestCampus != null &&
        tools.record == null &&
        tools.recall == null;
    final store = resources;
    final service = store?.agendaService;
    final generation = service?.accountGeneration;
    bool sameOwner() =>
        service != null &&
        identical(store?.agendaService, service) &&
        service.accountId == accountId &&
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

    if (campusAccess || tools.campusQuery) {
      _campusGranted = true;
    } else if (!canAsk || tools.notice != null) {
      _campusGranted = false;
    }
    final host = AssistantAgendaHost(
      service,
      agenda,
      valid,
      () {
        if (sameOwner()) store?.notifyAgendaChanged();
      },
      store: store,
      onEvent: tools.onEvent,
      refresh: (current: current, authorize: () => _authorizeCalendar(tools)),
    );
    final selection = agenda.selection;
    if (selection != null &&
        (selection.numbers.isEmpty ||
            selection.numbers.any((n) => n < 1 || n > 31))) {
      throw const AiException('请重新选择复习时段。');
    }
    final receipt = await turn.prepareActions(
      conversation: page,
      input: BridgeAiAgendaInput(
        alias: accountId,
        service: expected.id,
        number: BigInt.from(agenda.number),
        prompt: prompt,
        fullAccess: expected.fullAccess,
        mode: tools.readOnly
            ? BridgeAiActionMode.readOnly
            : tools.onBusiness == null
            ? BridgeAiActionMode.agenda
            : BridgeAiActionMode.businessEnabled,
        notice: tools.notice,
        requestCampus: canAsk && !tools.campusQuery && !campusAccess,
        chooseCampus: canAsk && tools.campus == null,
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
    return _publishReceipt(tools, receipt);
  }

  Future<String?> _publishReceipt(
    AiTurnTools tools,
    BridgeAiAgendaReceipt receipt,
  ) async {
    await validateOwner();
    if (!current()) return null;
    tools.onEvent?.call(AiActivity.agenda, switch (receipt.status) {
      BridgeAiAgendaStatus.applied => AiPhase.applied,
      BridgeAiAgendaStatus.declined => AiPhase.declined,
      BridgeAiAgendaStatus.failed => AiPhase.failed,
      BridgeAiAgendaStatus.unknown => AiPhase.unknown,
    });
    tools.agenda!.onReceipt(switch (receipt.status) {
      BridgeAiAgendaStatus.applied => AiAgendaStatus.applied,
      BridgeAiAgendaStatus.declined => AiAgendaStatus.declined,
      BridgeAiAgendaStatus.failed => AiAgendaStatus.failed,
      BridgeAiAgendaStatus.unknown => AiAgendaStatus.unknown,
    }, receipt.historyUnsaved);
    return receipt.message;
  }

  Future<void> finish({
    required BridgeAiTurn turn,
    required BridgeAiConversation page,
    required AiTurnTools tools,
    required String prompt,
    required void Function(String) emit,
    required Future<String> Function(AiBusinessInteraction, BridgeAiBusiness)
    business,
    required Future<void> Function() rebind,
  }) async {
    final next = await turn.finishActions(conversation: page);
    if (!current()) return;
    if (next.business case final operation?) {
      final interaction = tools.onBusiness?.call();
      if (interaction == null || tools.readOnly) return;
      final answer = await business(interaction, operation);
      if (current()) emit(answer);
      return;
    }
    if (!next.requestCampus) {
      await _publish(next, tools, emit);
      return;
    }
    await _resume(turn, page, tools, prompt, emit, rebind, next.chooseCampus);
  }

  Future<void> _publish(
    BridgeAiNext next,
    AiTurnTools tools,
    void Function(String) emit,
  ) async {
    if (next.receipt case final receipt?) {
      final answer = await _publishReceipt(tools, receipt);
      if (answer != null && current()) emit(answer);
      return;
    }
    if (next.question case final question?) {
      emit(question);
      return;
    }
  }

  Future<({AiCampus? campus})?> _ask(
    AiTurnTools tools,
    bool chooseCampus,
  ) async {
    if (!current()) return null;
    tools.onEvent?.call(
      AiActivity.campus,
      chooseCampus ? AiPhase.interaction : AiPhase.confirmation,
    );
    final grant = await tools.requestCampus?.call(chooseCampus);
    if (!current()) return null;
    final allowed = grant != null && (!chooseCampus || grant.campus != null);
    tools.onEvent?.call(
      AiActivity.campus,
      allowed ? AiPhase.authorized : AiPhase.declined,
    );
    return allowed ? grant : null;
  }

  Future<void> _resume(
    BridgeAiTurn turn,
    BridgeAiConversation page,
    AiTurnTools tools,
    String prompt,
    void Function(String) emit,
    Future<void> Function() rebind,
    bool chooseCampus,
  ) async {
    final source = campus;
    final grant = await _ask(tools, chooseCampus);
    if (!current()) return;
    if (source == null ||
        grant == null ||
        (chooseCampus && grant.campus == null)) {
      emit('未获本轮许可，没有查询或发送校园数据。');
      return;
    }
    Future<bool> valid() async {
      await validateOwner();
      return current();
    }

    if (!await valid()) return;
    _campusGranted = true;
    await source.bind(turn, accountId, grant.campus, valid, current);
    if (!await valid()) return;
    await rebind();
    if (!await valid()) return;
    await for (final text in assistantReply(
      turn,
      prompt,
      page,
      onCard: onCard,
      onEvent: onEvent,
    )) {
      if (!current()) return;
      emit(text);
    }
    if (await valid()) {
      final next = await turn.finishActions(conversation: page);
      if (current()) await _publish(next, tools, emit);
    }
  }
}

Stream<String> assistantReply(
  BridgeAiTurn turn,
  String prompt,
  BridgeAiConversation page, {
  void Function(BridgeAiCard)? onCard,
  Future<void> Function(BridgeAiEvent)? onEvent,
}) async* {
  await for (final chunk in turn.chat(prompt: prompt, conversation: page)) {
    if (chunk.failure case final failure?)
      throw BridgeAiError(failure: failure);
    if (chunk.event case final event?) {
      await onEvent?.call(event);
    } else if (chunk.card case final card?) {
      onCard?.call(card);
    } else {
      yield chunk.text;
    }
  }
}

extension AssistantExecution on BridgeAiEvent {
  AiActivity get tool => switch (activity) {
    BridgeAiActivity.campus => AiActivity.campus,
    BridgeAiActivity.classrooms => AiActivity.classrooms,
    BridgeAiActivity.study => AiActivity.study,
    BridgeAiActivity.records => AiActivity.records,
    BridgeAiActivity.guide => AiActivity.guide,
    BridgeAiActivity.memory => AiActivity.memory,
  };
  AiPhase get status => switch (phase) {
    BridgeAiPhase.started => AiPhase.started,
    BridgeAiPhase.completed => AiPhase.completed,
    BridgeAiPhase.failed => AiPhase.failed,
    BridgeAiPhase.saved => AiPhase.saved,
    BridgeAiPhase.forgotten => AiPhase.forgotten,
    BridgeAiPhase.recalled => AiPhase.recalled,
    BridgeAiPhase.skipped => AiPhase.skipped,
  };
}
