import 'dart:async';
import 'dart:typed_data' show Uint32List;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'assistant_profiles.dart';
import 'assistant_history.dart';
import 'assistant_probe.dart';
import 'assistant_failure.dart';
import '../bridge/live_bridge_adapter.dart';
import 'assistant_business.dart';
import '../store/resource_store.dart';
import 'agent/decoded_events.dart';
import 'agent/runner.dart';
import 'agent/ui_host.dart';
import 'assistant_memories.dart';

part 'assistant_interaction.dart';

Academic agentAcademic(ResourceStore? store) =>
    switch (store?.accountScopeSnapshot.academic) {
      null => Academic.unknown,
      StudentKind.undergraduate => Academic.undergraduate,
      StudentKind.graduate => Academic.graduate,
    };

Campus agentCampus(ResourceStore? store) =>
    switch (store?.accountScopeSnapshot.effectiveCampus) {
      null => Campus.unknown,
      CampusArea.beijing => Campus.beijing,
      CampusArea.hangzhou => Campus.hangzhou,
    };

typedef AgentHandles = ({
  BridgeClient? client,
  BridgeAgendaStore? agenda,
  BridgeAiMemories memories,
});
typedef OpenAgent =
    Future<BridgeAgentSession> Function(
      BridgeAgentConfig,
      BridgeAgentHistoryTurn,
      AgentHandles,
    );

abstract interface class AssistantChatOwner implements AiService {
  ResourceStore? get resources;
  AssistantBusiness? get business;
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
  Future<void>? _settling;

  bool waitingFor(AiTaskAuthentication request) =>
      _chat?.waitingFor(request) == true;
  void authenticated(AiTaskAuthentication request, AssistantChat next) =>
      _chat?.authenticated(request, next);
  void reset() {
    _chat?.cancel();
    final previous = _agent;
    if (previous != null) {
      if (_stopping case final pending?) {
        late final Future<void> cleanup;
        cleanup = pending.whenComplete(() {
          try {
            previous.dispose();
          } finally {
            if (identical(_stopping, cleanup)) _stopping = null;
          }
        });
        _stopping = cleanup;
        unawaited(cleanup);
      } else {
        previous.dispose();
      }
    }
    _agent = null;
    _agentKey = null;
    _agentProfile = null;
    _agentUsesKey = (_) => false;
  }

  Future<void> close() async {
    reset();
    while (true) {
      final settling = _settling;
      final stopping = _stopping;
      if (settling == null && stopping == null) break;
      if (settling != null) {
        try {
          await settling;
        } on Object {
          // 关闭阶段仅等待在途轮次结束并释放本地句柄。
        }
      }
      if (stopping != null) {
        try {
          await stopping;
        } on Object {
          // 关闭阶段仅等待取消与旧会话句柄销毁完成。
        }
      }
    }
  }

  Stream<String> send(
    String prompt,
    AiModelProfile profile,
    String id,
    AiTurnTools tools,
    List<AiImageAttachment> images, {
    List<BhpanLocalFile> files = const [],
    bool webSearch = true,
  }) => _AssistantChat(
    this,
    prompt,
    profile,
    id,
    tools,
    List.unmodifiable(images),
    List.unmodifiable(files),
    webSearch: webSearch,
  ).output.stream;
}

Future<BridgeAgentSession> openAgentSession(
  BridgeAgentConfig config,
  BridgeAgentHistoryTurn history,
  AgentHandles handles,
) => BridgeAgentSession.openSaved(
  config: config,
  client: handles.client!,
  agenda: handles.agenda,
  memories: handles.memories,
  saved: history,
);

final class _AssistantTransferTask implements BhpanTransferTask {
  _AssistantTransferTask(this.control);

  final BridgeBhpanTransfer control;
  bool _disposed = false;

  @override
  void cancel() {
    if (_disposed) return;
    control.cancel();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    control.dispose();
  }

  @override
  Future<BhpanTransferProgress> progress() async {
    if (_disposed) {
      return const BhpanTransferProgress(
        phase: BhpanTransferPhase.cancelled,
        bytes: 0,
        total: 0,
      );
    }
    return control.progress();
  }
}

final class _AssistantChat {
  _AssistantChat(
    this.owner,
    this.prompt,
    this.profile,
    this.id,
    this.tools,
    this.images,
    this.files, {
    this.webSearch = true,
  });
  final List<AiImageAttachment> images;
  final List<BhpanLocalFile> files;
  final bool webSearch;
  AssistantChat owner;
  final String prompt;
  final AiModelProfile profile;
  final String id;
  final AiTurnTools tools;
  late final output = StreamController<String>(
    sync: true,
    onListen: start,
    onCancel: cancel,
  );
  late AccountSecretBox binding;
  late bool Function(String) usesKey;
  late BridgeAgentSession session;
  AiProfile? _savedProfile;
  BridgeAgentHistoryTurn? history;
  final appActions = UiAppActions();
  AgentTurnRunner? runner;
  AiBusinessInteraction? interaction;
  AiTaskAuthentication? authentication;
  Completer<bool>? login;
  int? generation;
  bool stopped = false, finished = false, _saved = false;
  final _settled = Completer<void>();
  final answer = StringBuffer();
  final outcomes = <int, BridgeAgentOutcome>{};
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
    final watch = Stopwatch()..start();
    try {
      if (owner.closed()) return;
      if (images.isNotEmpty && profile.probe?.vision == AiSupport.unsupported) {
        throw const AiException('当前模型不支持图片输入，请切换支持视觉的模型或移除图片');
      }
      owner._chat?.cancel(supersede: true);
      final previousDone = owner._settling;
      owner._chat = this;
      owner._settling = _settled.future;
      tools.control?.bind(() {
        if (!current) return false;
        cancel(supersede: true);
        return true;
      });
      tools.onEvent?.call(AiActivity.assistant, AiPhase.started);
      if (previousDone != null) await previousDone;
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
          late final Future<void> settled;
          settled = tracked
              .then<void>((_) {}, onError: (Object _) {})
              .whenComplete(() {
                if (identical(owner._stopping, settled)) owner._stopping = null;
              });
          owner._stopping = settled;
          unawaited(settled);
          return tracked;
        },
        interact: interact,
        reauth: reauth,
      );
      await active.run(() => session.startTurn(input: turnInput));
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
        final resources = owner.service.resources;
        output.addError(
          diagnoseAssistantFailure(
            error,
            resources?.isDisposed == false ? resources?.diagnostics : null,
            watch.elapsed,
          ),
        );
      }
    } finally {
      finished = true;
      tools.control?.clear();
      if (identical(owner._chat, this)) owner._chat = null;
      if (stopped) {
        if (owner._stopping case final pending?) await pending;
      }
      await _saveInterrupted();
      history?.dispose();
      history = null;
      if (identical(owner._settling, _settled.future)) owner._settling = null;
      if (!_settled.isCompleted) _settled.complete();
      await output.close();
    }
  }

  BridgeAgentTurnInput get turnInput => BridgeAgentTurnInput(
    kind: BridgeAgentTurnKind.userMessage,
    text: prompt,
    images: images.isEmpty ? null : [for (final image in images) image.bytes],
    files: files.isEmpty
        ? null
        : [
            for (final file in files)
              BridgeLocalFileInput(path: file.path, name: file.name),
          ],
    webSearch: webSearch && !(_savedProfile?.webSearchDisabled ?? false),
  );

  Future<bool> save() async {
    _saved = true;
    try {
      await history!.finish(
        prompt: prompt,
        answer: answer.isEmpty ? '已在本机展示结果。' : answer.toString(),
        calls: usage!.requests,
        outcomes: outcomes.values.toList(),
        reads: const [],
      );
      return true;
    } on BridgeAiError {
      return false;
    }
  }

  Future<void> _saveInterrupted() async {
    if (_saved || outcomes.isEmpty || history == null || owner.closed()) return;
    _saved = true;
    try {
      await history!.finish(
        prompt: prompt,
        answer: _interruptedAnswer(),
        calls: usage?.requests ?? 0,
        outcomes: outcomes.values.toList(),
        reads: const [],
      );
    } on Object {
      // 记账失败不覆盖已发生的业务状态，交由后续核对。
    }
  }

  String _interruptedAnswer() {
    if (answer.isNotEmpty) return answer.toString();
    final items = <String>[
      for (final item in outcomes.values) _formatOutcome(item),
    ];
    final prefix = stopped ? '已停止后续步骤：' : '对话中断，已有执行记录：';
    return '$prefix${items.join('；')}。';
  }

  String _formatOutcome(BridgeAgentOutcome item) {
    final action = item.actionLabel.trim();
    final subject = action.isEmpty
        ? '「${item.target}」'
        : '$action「${item.target}」';
    final reason = item.reason?.trim() ?? '';
    final status = switch (item.state) {
      BridgeAgentWriteState.succeeded => '已核实生效',
      BridgeAgentWriteState.failed => reason.isEmpty ? '办理失败' : '办理失败（$reason）',
      BridgeAgentWriteState.declined => '已取消办理',
      BridgeAgentWriteState.uncertain => '结果未知，请勿重复提交',
    };
    return '$subject$status';
  }

  bool get offline => owner.service.business?.writes.offline.value ?? true;
  Future<T> withHandles<T>(Future<T> Function(AgentHandles) action) {
    final source =
        owner.service.business?.client ??
        owner.service.resources?.activeBridgeClient;
    Future<T> run(BridgeAiMemories memories) async {
      await binding.validate();
      if (!current || generation != owner.service.resources?.sessionGeneration)
        throw const AiException('会话已变更');
      if (source is LiveBridgeSessionClient &&
          source.accountId != binding.accountId)
        throw const AiException('业务账号已变更');
      return action((
        client: source is AgentClientSource
            ? (source as AgentClientSource).agentClient
            : null,
        agenda: source is LiveBridgeSessionClient ? source.agentAgenda : null,
        memories: memories,
      ));
    }

    return owner.service.withMemories(run);
  }

  Object get sessionIdentity => (
    offline,
    owner.service.resources?.sessionGeneration,
    id,
    tools.agenda?.session,
    profile.id,
    profile.protocol,
    binding.authGeneration,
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
    _savedProfile = saved;
    checkProfileKeys(bound.profiles, [prompt, saved.baseUrl, saved.model]);
    final key = connectionKey(saved, saved.baseUrl.trim(), null);
    usesKey = (other) => other == key;
    if (!current) return;
    final db = await owner._database();
    if (!current) return;
    final turn = history = await db.beginAgent(
      account: binding.accountId,
      service: profile.id,
      id: id,
    );
    if (!current) return;
    final config = BridgeAgentConfig(
      accountId: binding.accountId,
      authGeneration: binding.authGeneration,
      sessionId: id,
      baseUrl: saved.baseUrl.trim(),
      model: saved.model,
      apiKey: key,
      options: BridgeAiProviderOptions(
        protocol: ProtocolFamily.values.byName(saved.protocol.name),
        dialect: Dialect.values.byName(saved.dialect.name),
        nonStreaming: saved.probe?.nonStreaming == true,
        reasoningEffort: BridgeAiReasoningEffort.values.byName(
          saved.reasoningEffort.name,
        ),
      ),
      campus: agentCampus(owner.service.resources),
      academic: agentAcademic(owner.service.resources),
      appActions: tools.hostActions != null,
      visionUnsupported: saved.probe?.vision == AiSupport.unsupported,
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
        (handles) => owner.service.openAgent(config, turn, handles),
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
  }

  void _changed(List<DataScope> scopes) {
    final store = owner.service.resources;
    for (final scope in scopes) {
      switch (scope) {
        case DataScope.memory:
          if (owner.service.memories case final AccountMemories memories)
            memories.notifyChanged();
        case DataScope.agenda:
          store?.agendaService?.externalWrite(
            agendaTime(campusDate(DateTime.now())),
          );
          store?.notifyAgendaChanged();
        case DataScope.schoolCache:
          unawaited(store?.reloadAllLocalAndMarkDynamicStale());
      }
    }
  }

  Future<void> _recordWebSearchDisabled(AiProfile saved) async {
    try {
      await owner._store.recordWebSearchDisabled(saved);
    } on Object {
      // 保存失败时当前会话仍可继续使用已降级的模型连接。
    }
  }

  void event(DecodedAgentEvent value) {
    if (!current && value is! AgentDataChangedEvent) return;
    switch (value) {
      case AgentDataChangedEvent(:final scopes):
        if (sameSession) _changed(scopes);
      case AgentWebSearchDisabledEvent():
        final saved = _savedProfile;
        if (sameSession && saved != null && !saved.webSearchDisabled) {
          _savedProfile = saved.withWebSearchDisabled();
          unawaited(_recordWebSearchDisabled(saved));
        }
      case AgentProgressEvent():
        tools.onTask(const AiTaskProgress(AiTaskPhase.running));
      case AgentReasoningDeltaEvent(:final text):
        tools.onTask(AiReasoningDelta(text));
      case AgentTextDeltaEvent(:final text):
        answer.write(text);
        output.add(text);
      case AgentTextResetEvent():
        answer.clear();
        tools.onTask(const AiTextReset());
      case AgentToolStepEvent(:final step):
        tools.onTask(
          AiToolStep(
            stepId: step.stepId,
            title: step.title,
            summary: step.summary,
            state: AiToolStepState.values.byName(step.state.name),
            detail: step.detail,
          ),
        );
      case AgentReadCardEvent(:final readCard):
        tools.onTask(AiReadCard(projectHistoryCard(readCard)));
      case AgentReceiptCardEvent(:final item):
        outcomes[item.operation] = BridgeAgentOutcome(
          actionLabel: item.actionLabel,
          target: item.target,
          state: item.state,
          reason: item.reason,
        );
        tools.onTask(receipt(item));
      case AgentFileDeliveryCardEvent(:final deliveryCard):
        final boundSession = session;
        tools.onTask(
          AiFileDeliveryCard(
            items: [
              for (final item in deliveryCard.items)
                AiFileDeliveryItem(
                  deliveryId: item.deliveryId,
                  name: item.name,
                  sourceLabel: item.sourceLabel,
                  sizeBytes: item.sizeBytes,
                  sizeText: item.sizeText,
                  isFolder: item.isFolder,
                  canBatchZip: item.canBatchZip,
                ),
            ],
            createTransfer: () => _AssistantTransferTask(BridgeBhpanTransfer()),
            download:
                (
                  deliveryId,
                  destPath, {
                  required overwrite,
                  required transfer,
                }) async {
                  if (transfer is! _AssistantTransferTask) {
                    throw const AiException('传输控制句柄无效');
                  }
                  final watch = Stopwatch()..start();
                  try {
                    final result = await boundSession.downloadDeliveredFile(
                      deliveryId: deliveryId,
                      destPath: destPath,
                      overwrite: overwrite,
                      transfer: transfer.control,
                    );
                    return (bytes: result.bytes, batch: result.batch);
                  } on Object catch (error) {
                    final resources = owner.service.resources;
                    throw diagnoseAssistantFailure(
                      error,
                      resources?.isDisposed == false
                          ? resources?.diagnostics
                          : null,
                      watch.elapsed,
                    );
                  }
                },
            downloadBhpanZip:
                (
                  deliveryIds,
                  zipName,
                  destPath, {
                  required overwrite,
                  required transfer,
                }) async {
                  if (transfer is! _AssistantTransferTask) {
                    throw const AiException('传输控制句柄无效');
                  }
                  final watch = Stopwatch()..start();
                  try {
                    final result = await boundSession.downloadDeliveredBhpanZip(
                      deliveryIds: deliveryIds,
                      zipName: zipName,
                      destPath: destPath,
                      overwrite: overwrite,
                      transfer: transfer.control,
                    );
                    return (bytes: result.bytes, batch: result.batch);
                  } on Object catch (error) {
                    final resources = owner.service.resources;
                    throw diagnoseAssistantFailure(
                      error,
                      resources?.isDisposed == false
                          ? resources?.diagnostics
                          : null,
                      watch.elapsed,
                    );
                  }
                },
          ),
        );
      case AgentFinishedEvent(
        :final usage,
        :final failure,
        :final providerIssue,
        :final httpStatus,
      ):
        if (failure != null) {
          throw BridgeAiError(
            failure: failure,
            providerIssue: providerIssue,
            httpStatus: httpStatus,
          );
        }
        this.usage = usage;
        if (usage case final count?) {
          if (sameSession && count.tools > 0) {
            owner.service.resources?.notifyDormitoryBindingChanged();
          }
          tools.onTask(
            AiTaskUsage(
              requests: count.requests,
              tools: count.tools,
              inputTokens: count.inputTokens,
              outputTokens: count.outputTokens,
            ),
          );
        }
      case AgentNeedEvent():
        throw StateError('交互请求应由运行器处理');
    }
  }
}
