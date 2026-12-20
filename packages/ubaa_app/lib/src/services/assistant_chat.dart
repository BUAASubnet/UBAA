import 'dart:async';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'assistant_profiles.dart';
import 'assistant_history.dart';
import 'assistant_probe.dart';
import 'assistant_failure.dart';
import '../bridge/live_bridge_adapter.dart';
import 'assistant_business.dart';
import '../store/resource_store.dart';
import 'agent/runner.dart';
import 'agent/ui_host.dart';
import 'assistant_memories.dart';

part 'assistant_interaction.dart';

BridgeAgentAcademic agentAcademic(ResourceStore? store) =>
    switch (store?.accountScopeSnapshot.academic) {
      null => BridgeAgentAcademic.unknown,
      StudentKind.undergraduate => BridgeAgentAcademic.undergraduate,
      StudentKind.graduate => BridgeAgentAcademic.graduate,
    };

BridgeAgentCampus agentCampus(ResourceStore? store) =>
    switch (store?.accountScopeSnapshot.effectiveCampus) {
      null => BridgeAgentCampus.unknown,
      CampusArea.beijing => BridgeAgentCampus.beijing,
      CampusArea.hangzhou => BridgeAgentCampus.hangzhou,
    };

typedef AgentHandles = ({
  BridgeClient? client,
  BridgeAgendaStore? agenda,
  BridgeAiMemories? memories,
});
typedef OpenAgent =
    Future<BridgeAgentSession> Function(
      BridgeSharedAccount,
      BridgeAgentConfig,
      BridgeAgentHistoryTurn?,
      AgentHandles,
    );

abstract interface class AssistantChatOwner implements AiService {
  ResourceStore? get resources;
  AssistantBusiness? get business;
  Future<BridgeSharedAccount> Function(SharedAccountBinding) get capture;
  OpenAgent get openAgent;
  Future<T> withMemories<T>(Future<T> Function(BridgeAiMemories) action);
}

final class AssistantChat {
  AssistantChat(this.service, this._store, this._database, this.closed);
  final AssistantChatOwner service;
  final AiProfileStore _store;
  final Future<BridgeAiHistory> Function() _database;
  final bool Function() closed;
  AiModelProfile? _agentProfile;
  _AssistantChat? _chat;
  BridgeAgentSession? _agent;
  Object? _agentKey;
  bool Function(String) _agentUsesKey = (_) => false;
  Future<void>? _stopping;

  bool waitingFor(AiTaskAuthentication request) =>
      _chat?.waitingFor(request) == true;
  void authenticated(AiTaskAuthentication request, AssistantChat next) =>
      _chat?.authenticated(request, next);
  void reset() {
    _chat?.cancel();
    final previous = _agent;
    if (previous != null) {
      if (_stopping case final pending?) {
        final cleanup = pending.whenComplete(previous.dispose);
        _stopping = cleanup;
        unawaited(
          cleanup.whenComplete(() {
            if (identical(_stopping, cleanup)) _stopping = null;
          }),
        );
      } else {
        previous.dispose();
      }
    }
    _agent = null;
    _agentKey = null;
    _agentProfile = null;
    _agentUsesKey = (_) => false;
  }

  Stream<String> send(
    String prompt,
    AiModelProfile profile,
    String? id,
    AiTurnTools tools,
    List<AiImageAttachment> images,
  ) => _AssistantChat(
    this,
    prompt,
    profile,
    id,
    tools,
    List.unmodifiable(images),
  ).output.stream;
}

Future<BridgeAgentSession> openAgentSession(
  BridgeSharedAccount scope,
  BridgeAgentConfig config,
  BridgeAgentHistoryTurn? history,
  AgentHandles handles,
) => history == null
    ? BridgeAgentSession.open(
        scope: scope,
        client: handles.client!,
        agenda: handles.agenda,
        memories: handles.memories,
        config: config,
      )
    : BridgeAgentSession.openSaved(
        scope: scope,
        config: config,
        client: handles.client!,
        agenda: handles.agenda,
        memories: handles.memories,
        saved: history,
      );

final class _AssistantChat {
  _AssistantChat(
    this.owner,
    this.prompt,
    this.profile,
    this.id,
    this.tools,
    this.images,
  );
  final List<AiImageAttachment> images;
  AssistantChat owner;
  final String prompt;
  final AiModelProfile profile;
  final String? id;
  late final bool memoryEnabled;
  final AiTurnTools tools;
  late final output = StreamController<String>(
    sync: true,
    onListen: start,
    onCancel: cancel,
  );
  late SharedAccountBinding binding;
  late bool Function(String) usesKey;
  late BridgeAgentSession session;
  BridgeAgentHistoryTurn? history;
  final appActions = UiAppActions();
  AgentTurnRunner? runner;
  AiBusinessInteraction? interaction;
  AiTaskAuthentication? authentication;
  Completer<bool>? login;
  int? generation;
  bool stopped = false, finished = false;
  final answer = StringBuffer();
  final outcomes = <BigInt, BridgeAgentOutcome>{};
  final reads = <BridgeAiHistoryCard>[];
  BridgeAgentUsage? usage;
  bool get current =>
      !stopped &&
      identical(owner._chat, this) &&
      !owner.closed() &&
      output.hasListener;
  void cancel({bool supersede = false}) {
    if (stopped || finished) return;
    stopped = true;
    interaction?.dismiss?.call();
    if (runner case final active?) {
      unawaited(active.cancel(supersede: supersede));
    }
    tools.onEvent?.call(AiActivity.assistant, AiPhase.cancelled);
  }

  bool get sameSession =>
      !owner.closed() &&
      identical(session, owner._agent) &&
      generation == owner.service.resources?.sessionGeneration &&
      owner.service.resources?.isDisposed != true;
  Future<bool> valid() async {
    if (!sameSession) return false;
    await binding.validate();
    final saved = (await owner._store.load()).firstOrNull;
    return sameSession &&
        saved != null &&
        usesKey(saved.apiKey) &&
        displayProfile(saved).matchesTask(profile) &&
        saved.probe == profile.probe &&
        await owner._store.assistantEnabled() &&
        sameSession;
  }

  Future<void> start() async {
    try {
      if (owner.closed()) return;
      if (images.isNotEmpty && profile.probe?.vision == AiSupport.unsupported) {
        throw const AiException('当前模型不支持图片输入，请切换支持视觉的模型或移除图片');
      }
      owner._chat?.cancel(supersede: true);
      owner._chat = this;
      tools.control?.bind(() {
        if (!current) return false;
        cancel(supersede: true);
        return true;
      });
      tools.onEvent?.call(AiActivity.assistant, AiPhase.started);
      if (owner.service.sensitiveInput(prompt) ||
          (tools.notice != null && owner.service.sensitiveInput(tools.notice!)))
        throw const AiException('请删除消息中的凭据。密钥和密码只能在本机设置页填写。');
      if (owner._stopping case final pending?) await pending;
      if (!current) return;
      await connect();
      if (!current) return;
      final active = runner = AgentTurnRunner(
        session,
        valid: valid,
        onEvent: event,
        trackStop: (stop) {
          final tracked =
              owner.service.business?.writes.trackWrite(stop) ?? stop;
          final settled = tracked.then<void>((_) {}, onError: (Object _) {});
          owner._stopping = settled;
          unawaited(
            settled.whenComplete(() {
              if (identical(owner._stopping, settled)) owner._stopping = null;
            }),
          );
          return tracked;
        },
        interact: interact,
        reauth: reauth,
      );
      await active.run(
        () => session.startTurn(
          input: turnInput,
          limits: const BridgeAgentLimits(
            maxRounds: 24,
            maxTools: 48,
            maxRequests: 25,
          ),
        ),
      );
      if (!current) return;
      if (usage == null && login?.isCompleted == true) return;
      if (usage == null) throw const AiException('对话已中断，请核对已有结果');
      final saved = await save();
      if (!current) return;
      tools.onTask(
        AiTaskFinished(
          stop: AiTaskStop.finished,
          historySaved: saved,
          hasMessage: answer.isNotEmpty,
        ),
      );
      tools.onEvent?.call(AiActivity.assistant, AiPhase.completed);
    } on Object catch (error) {
      if (!stopped && output.hasListener) {
        tools.onEvent?.call(AiActivity.assistant, assistantFailurePhase(error));
        output.addError(assistantFailure(error));
      }
    } finally {
      finished = true;
      history?.dispose();
      history = null;
      tools.control?.clear();
      if (identical(owner._chat, this)) owner._chat = null;
      if (stopped) {
        if (owner._stopping case final pending?) await pending;
      }
      await output.close();
    }
  }

  BridgeAgentTurnInput get turnInput {
    if (tools.agenda?.selection case final selection?) {
      return BridgeAgentTurnInput(
        kind: BridgeAgentTurnKind.commitDraft,
        draftRef: selection.cardId,
        selectedItemRefs: selection.itemRefs,
      );
    }
    if (tools.notice case final notice?) {
      return BridgeAgentTurnInput(
        kind: BridgeAgentTurnKind.importNotice,
        notice: notice,
      );
    }
    return BridgeAgentTurnInput(
      kind: BridgeAgentTurnKind.userMessage,
      text: prompt,
      images: images.isEmpty ? null : [for (final image in images) image.bytes],
    );
  }

  Future<bool> save() async {
    final turn = history;
    if (turn == null) return false;
    try {
      await turn.finish(
        prompt: AiImageAttachment.history(prompt, images.length),
        answer: answer.isEmpty ? '已在本机展示结果。' : answer.toString(),
        calls: usage!.requests,
        outcomes: outcomes.values.toList(),
        reads: reads,
      );
      return true;
    } on BridgeAiError {
      return false;
    }
  }

  bool get offline => owner.service.business?.writes.offline.value ?? true;
  Future<T> withHandles<T>(Future<T> Function(AgentHandles) action) {
    final source =
        owner.service.business?.client ??
        owner.service.resources?.activeBridgeClient;
    Future<T> run(BridgeAiMemories? memories) async {
      await binding.validate();
      if (!current || generation != owner.service.resources?.sessionGeneration)
        throw const AiException('会话已变更');
      if (source is LiveBridgeSessionClient &&
          source.accountId != binding.account.id)
        throw const AiException('业务账号已变更');
      return action((
        client: source is AgentClientSource
            ? (source as AgentClientSource).agentClient
            : null,
        agenda: source is LiveBridgeSessionClient ? source.agentAgenda : null,
        memories: memories,
      ));
    }

    return memoryEnabled ? owner.service.withMemories(run) : run(null);
  }

  Object get sessionIdentity => (
    offline,
    owner.service.resources?.sessionGeneration,
    id,
    tools.agenda?.session,
    memoryEnabled,
    profile.id,
    profile.protocol,
    binding.generation,
    agentCampus(owner.service.resources),
    agentAcademic(owner.service.resources),
  );

  Future<void> connect() async {
    generation = owner.service.resources?.sessionGeneration;
    final bound = await owner._store.loadBound();
    binding = bound.binding;
    final saved = bound.profiles.firstOrNull;
    if (saved == null ||
        !displayProfile(saved).matchesTask(profile) ||
        !saved.consentConfirmed ||
        saved.name != profile.name ||
        saved.probe != profile.probe ||
        !await owner._store.assistantEnabled())
      throw const AiException('助手已停用或模型服务已变更');
    checkProfileKeys(bound.profiles, [
      prompt,
      ?tools.notice,
      saved.baseUrl,
      saved.model,
    ]);
    final key = connectionKey(saved, saved.baseUrl.trim(), null);
    usesKey = (other) => other == key;
    memoryEnabled = id != null && (await owner.service.memories.read()).enabled;
    if (!current) return;
    final scope = await owner.service.capture(binding);
    try {
      if (!current) return;
      if (id != null) {
        final db = await owner._database();
        if (!current) return;
        history = await db.beginAgent(
          scope: scope,
          account: binding.account.id,
          service: profile.id,
          id: id!,
        );
      }
      if (!current) return;
      final config = BridgeAgentConfig(
        accountId: binding.account.id,
        authGeneration: BigInt.from(binding.generation),
        sessionId: id ?? 'temporary',
        baseUrl: saved.baseUrl.trim(),
        model: saved.model,
        apiKey: key,
        options: BridgeAiProviderOptions(
          protocol: BridgeAiProtocol.values.byName(saved.protocol.name),
          dialect: BridgeAiDialect.values.byName(saved.dialect.name),
          nonStreaming: saved.probe?.nonStreaming == true,
        ),
        campus: agentCampus(owner.service.resources),
        academic: agentAcademic(owner.service.resources),
        appActions: tools.hostActions != null,
        memoryEnabled: memoryEnabled,
        offline: offline,
      );
      final identity = sessionIdentity;
      if (owner._agentKey != identity ||
          !identical(owner._chat, this) ||
          owner._agent == null ||
          owner._agentProfile?.matchesTask(profile) != true ||
          owner._agentProfile?.probe != profile.probe ||
          !owner._agentUsesKey(key)) {
        final fresh = await withHandles(
          (handles) => owner.service.openAgent(scope, config, history, handles),
        );
        if (!current) {
          fresh.dispose();
          return;
        }
        owner._agent?.dispose();
        owner._agent = fresh;
        owner._agentProfile = profile;
        owner._agentKey = identity;
        owner._agentUsesKey = usesKey;
      }
      session = owner._agent!;
    } finally {
      scope.dispose();
    }
  }

  void _changed(List<BridgeDataScope> scopes) {
    final store = owner.service.resources;
    for (final scope in scopes) {
      switch (scope) {
        case BridgeDataScope.memory:
          if (owner.service.memories case final AccountMemories memories)
            memories.notifyChanged();
        case BridgeDataScope.agenda:
          store?.agendaService?.externalWrite(
            agendaTime(campusDate(DateTime.now())),
          );
          store?.notifyAgendaChanged();
        case BridgeDataScope.schoolCache:
          unawaited(store?.syncMutationSeq());
      }
    }
  }

  void event(BridgeAgentEvent value) {
    if (!current && value.kind != BridgeAgentEventKind.dataChanged) return;
    switch (value.kind) {
      case BridgeAgentEventKind.dataChanged:
        if (sameSession) _changed(value.scopes!);
      case BridgeAgentEventKind.progress:
        tools.onTask(const AiTaskProgress(AiTaskPhase.running));
      case BridgeAgentEventKind.reasoningDelta:
        tools.onTask(AiReasoningDelta(value.text!));
      case BridgeAgentEventKind.textDelta:
        answer.write(value.text!);
        output.add(value.text!);
      case BridgeAgentEventKind.textReset:
        answer.clear();
        tools.onTask(const AiTextReset());
      case BridgeAgentEventKind.toolStep:
        final step = value.toolStep!;
        tools.onTask(
          AiToolStep(
            stepId: step.stepId,
            title: step.title,
            summary: step.summary,
            state: AiToolStepState.values.byName(step.state.name),
            detail: step.detail,
          ),
        );
      case BridgeAgentEventKind.card:
        final card = value.card!;
        if (card.kind == BridgeAgentCardKind.read) {
          reads.add(card.read!);
          tools.onTask(AiReadCard(projectHistoryCard(card.read!)));
          return;
        }
        if (card.kind == BridgeAgentCardKind.receipt) {
          final item = card.receipt!;
          outcomes[item.operation] = BridgeAgentOutcome(
            target: item.target,
            state: item.state,
          );
          tools.onTask(receipt(item));
          return;
        }
        tools.onCard(
          AiToolCard(
            title: card.title,
            range: '',
            draftId: card.draftRef,
            itemRefs: [for (final item in card.items) item.itemRef],
            rows: [
              for (final item in card.items)
                (
                  title: item.title,
                  timing: [
                    if (item.allDay) '全天',
                    item.start,
                    '至',
                    item.end,
                    ...item.conflicts,
                  ].join(' '),
                  location: null,
                  source: null,
                ),
            ],
            coverage: const [],
            unknown: false,
          ),
        );
      case BridgeAgentEventKind.finished:
        if (value.failure case final failure?)
          throw BridgeAiError(failure: failure);
        usage = value.usage;
        if (usage case final count?)
          tools.onTask(
            AiTaskUsage(
              requests: count.requests.toInt(),
              tools: count.tools.toInt(),
              inputTokens: count.inputTokens?.toInt(),
              outputTokens: count.outputTokens?.toInt(),
            ),
          );
      case BridgeAgentEventKind.need:
        throw StateError('交互请求应由运行器处理');
    }
  }
}
